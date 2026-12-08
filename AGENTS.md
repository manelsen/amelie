# AGENTS.md

Guia técnico único para desenvolvedores e agentes trabalhando no repositório `manelsen/amelie`.

## Visão geral

A Amélie é uma assistente de acessibilidade multimodal para WhatsApp e Telegram, escrita em Gleam (alvo Erlang/OTP na BEAM) com uma ponte Go para WhatsApp (`whatsmeow-bridge/`).

- **Aplicação Gleam (`src/`):** domínio tipado, core funcional puro, portas, adaptadores HTTP/SQLite e atores OTP.
- **Ponte WhatsApp (`whatsmeow-bridge/`):** serviço Go baseado em `go.mau.fi/whatsmeow` que mantém a sessão WhatsApp, fila de webhooks persistente (`webhook_queue.db`), download de mídias no spool privado `0700` e busca web segura (`/fetch`).
- **Canal Telegram:** integração nativa na aplicação Gleam com a Bot API (long polling supervisionado e webhook autenticado opcional).

## Arquitetura hexagonal

O código Gleam segue arquitetura hexagonal estrita, validada em CI por `test/arquitetura_test.gleam`:

```text
src/
├── dominio/          Tipos puros de domínio (Mensagem, Acao, Erro, Config, IdChat)
├── core/             Lógica funcional pura (comandos, prompts, extração HTML, anti-spam, métricas)
├── portas/           Contratos de entrada e saída (IAPorta, MensageriaPorta, TransacaoPorta, etc.)
├── adaptadores/      Integrações externas (Gemini, OpenRouter, Telegram, Whatsmeow, SQLite)
├── shell/            Orquestração de efeitos, filas OTP, manutenção, tratadores de mensagem
└── amelie_ffi.erl    FFI Erlang mínima (arquivos privados 0700, limpeza de mídia, utilitários BEAM)
```

Regras de fronteira:

- `dominio/` e `core/` não importam `adaptadores/` nem `shell/`.
- Funções `@external` ficam restritas à lista explícita verificada em `test/arquitetura_test.gleam`.
- Testes espelham a estrutura de `src/` sob `test/`, com utilitários compartilhados em `test/helpers/`.

## Pipeline de IA

- Catálogo de provedores e modelos em `config/providers.yaml`.
- Modelos padrão definidos em `src/dominio/config.gleam`:
  - `modelo_padrao = "gemini-3.5-flash-lite"` para mídias (imagem, áudio, vídeo, documentos e stickers);
  - `modelo_texto_padrao = "gemini-4-hydrogen"` para texto e resumos de bloco.
- Mensagens de texto passam `instrucao_sistema` explícita (`Option(String)`) até `system_instruction` no payload Gemini, sem heurística de divisão de strings.
- Resumos de bloco (E3) usam `serviceTier: "flex"` apenas em modelos `gemini-4-*` (`modelo_suporta_flex`), com fallback automático para `standard` em erros transitórios ou de capacidade (como HTTP 503).
- O prefixo recente mantém até 10 blocos para favorecer cache implícito no Gemini, e respostas HTTP 200 registram `usageMetadata` em log (`[Gemini] Uso (...)`).
- Resiliência na camada `shell/`: cache em memória (`cache_ia.gleam`), retry exponencial seletivo (`ia_resiliente.gleam`) e circuit breaker por provedor (`disjuntor.gleam`).

## Ponte Go (`whatsmeow-bridge/`)

Invariantes obrigatórios da ponte:

- Autenticação via `X-Amelie-Bridge-Token` (`BRIDGE_TOKEN` com mínimo de 32 caracteres) em todas as rotas.
- Escuta restrita a `127.0.0.1` (`BRIDGE_HOST=127.0.0.1`).
- Política estrita de conversas privadas (`chat_policy.go`): aceita apenas `s.whatsapp.net`, `lid`, `hosted` e `hosted.lid`; sai automaticamente de grupos (`g.us`) e descarta broadcasts/canais.
- Alinhamento ao protocolo WhatsApp Web: `PresenceAvailable` ao conectar, `ChatPresencePaused` antes de `SendMessage`, pausas de leitura/reação e `MessageKey` de DM sem `Participant`.
- Spool de mídia em `MEDIA_TEMP_DIR` validado como diretório privado `0700`, sem symlink, limite de 50 MiB.
- Endpoint `/fetch` com validação de IP público no `DialContext` e em cada redirecionamento (proteção SSRF).
- Recuperação de histórico (`history_recovery.go`): ignora `HistorySync` em troca de chip; em reconexões no mesmo número recupera até 15 mensagens sem resposta das últimas 6h.

## Comandos de desenvolvimento

Pré-requisitos: Gleam `1.19+`, Erlang/OTP `28`, Go `1.26+`.

```bash
# Gleam
gleam deps download
gleam format --check src test
gleam build --warnings-as-errors
gleam test

# Ponte Go
cd whatsmeow-bridge
gofmt -l .
go vet ./...
go test -race -count=1 ./...
CGO_ENABLED=0 go build -o /dev/null .

# Imagens de container (Podman multi-target)
podman build --target bridge -t localhost/amelie-bridge:latest .
podman build --target app    -t localhost/amelie-app:latest .

# Container unificado (Docker Compose)
docker compose up -d --build
```

## CI e automação

Workflows em `.github/workflows/`:

- `ci.yml`: formatação, build com `--warnings-as-errors` e `gleam test`; `gofmt`, `go vet`, `go test -race` e `go build` na ponte Go.
- `pr-agent.yml`: revisão automatizada em pull requests.
- `update-whatsmeow.yml`: agenda diária que atualiza `go.mau.fi/whatsmeow`, roda os testes Go e abre/faz merge automático do PR quando verde.

## Segurança, privacidade e fluxo de PR

- Nunca commite segredos (`.env`, `.env.bridge`, `.env.app`), bancos (`db/`) ou identificadores reais de usuários (telefones, `@lid`s, mensagens privadas).
- Sempre mascare identificadores em logs (`privacidade.mascarar` no Gleam, `maskID` no Go).
- Consulte [SECURITY.md](SECURITY.md) antes de alterar webhooks, download de mídia, `ffprobe`, `/fetch` ou permissões de container.
- Mantenha 1 Issue por PR, com testes cobrindo caminho feliz e caminho de erro, `gleam format` e `gofmt` limpos.
