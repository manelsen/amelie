# Stage 1: Build do bridge Go (pure Go, sem CGO)
# Versão fixa, alinhada ao go.mod. Para builds reproduzíveis, fixe também o
# digest (golang:1.26-alpine@sha256:...) e deixe o Renovate atualizar.
FROM docker.io/library/golang:1.26-alpine AS go-builder

RUN apk add --no-cache gcc musl-dev

WORKDIR /bridge
COPY whatsmeow-bridge/go.mod whatsmeow-bridge/go.sum ./
RUN go mod download

COPY whatsmeow-bridge/ .
RUN CGO_ENABLED=0 GOOS=linux go build -o bridge .

# ---------------------------------------------------------------------------
# Stage 2: Build da aplicação Gleam
FROM ghcr.io/gleam-lang/gleam:v1.19.2-erlang-alpine AS gleam-builder

WORKDIR /app

RUN apk add --no-cache build-base sqlite-dev sqlite ccache

COPY gleam.toml manifest.toml ./
RUN gleam deps download

COPY src ./src
COPY config ./config
# ccache evita recompilar o NIF do esqlite3 (~48s) quando o fonte C não muda.
ENV CC="ccache gcc"
RUN --mount=type=cache,target=/root/.cache/ccache \
    gleam export erlang-shipment

# ---------------------------------------------------------------------------
# Stage 3a: Target enxuto apenas com o bridge Go (~25 MB, sem Erlang/ffmpeg/Python)
FROM docker.io/library/alpine:3.21 AS bridge

RUN apk add --no-cache ca-certificates tzdata \
    && mkdir -p /data/bridge /run/amelie-media

WORKDIR /bridge

COPY --from=go-builder /bridge/bridge /usr/local/bin/amelie-bridge
COPY entrypoint-bridge.sh /entrypoint-bridge.sh
RUN chmod +x /entrypoint-bridge.sh

CMD ["/entrypoint-bridge.sh"]

# ---------------------------------------------------------------------------
# Stage 3b: Target apenas com a aplicação Gleam (sem o binário do bridge)
FROM ghcr.io/gleam-lang/gleam:v1.19.2-erlang-alpine AS app

RUN apk add --no-cache sqlite-libs ca-certificates tzdata python3 py3-pillow ffmpeg libwebp-tools su-exec \
    && addgroup -S amelie \
    && adduser -S -D -H -G amelie -h /app amelie

WORKDIR /app

COPY --from=gleam-builder /app/build/erlang-shipment ./build/erlang-shipment
COPY --from=gleam-builder /app/config ./config

# Diretórios de volume e spool de mídia pré-criados para compatibilidade com --read-only.
RUN mkdir -p /data /run/amelie-media && chown amelie:amelie /data

COPY entrypoint-app.sh /entrypoint-app.sh
RUN chmod +x /entrypoint-app.sh

EXPOSE 4000

CMD ["/entrypoint-app.sh"]

# ---------------------------------------------------------------------------
# Stage 3c (padrão): Imagem all-in-one compatível com docker compose up --build
FROM app AS all-in-one

COPY --from=go-builder /bridge/bridge /usr/local/bin/amelie-bridge
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

CMD ["/entrypoint.sh"]
