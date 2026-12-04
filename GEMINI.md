# Amélie WhatsApp Bot (Gleam/BEAM)

Amélie is an intelligent WhatsApp assistant written in Gleam, targeting the Erlang/BEAM runtime. It utilizes a strict hexagonal architecture (Ports & Adapters) with a pure functional core, interacting with WhatsApp via a Go `whatsmeow` bridge and AI providers (Google Gemini primary, OpenRouter fallback/alternative).

## Project Overview

- **Version:** `1.0.0` (see [CHANGELOG.md](CHANGELOG.md))
- **Purpose:** Multimodal WhatsApp assistant capable of processing text, images, audio, video, documents, and stickers.
- **Architecture:** Ports & Adapters (Hexagonal Architecture).
- **Core Technologies:**
  - **Language:** [Gleam](https://gleam.run/) (Erlang target)
  - **Runtime:** Erlang/OTP (BEAM)
  - **HTTP Server:** [Mist](https://github.com/lpil/mist)
  - **Database:** SQLite (via [sqlight](https://github.com/lpil/sqlight))
  - **AI Providers:** Google Gemini (primary), OpenRouter (fallback/alternative)
  - **WhatsApp Bridge:** [whatsmeow](https://github.com/tulir/whatsmeow) (Go)
  - **Media Processing:** `ffmpeg`, Python PIL, and `libwebp-tools` (`webpmux`, `dwebp`)

## Directory Structure

```text
src/
├── adaptadores/      # Concrete implementations of ports (HTTP clients, SQLite, webhooks)
│   ├── armazenamento_sqlite.gleam
│   ├── cliente_http.gleam
│   ├── config_sqlite.gleam
│   ├── gemini_diagnostico.gleam
│   ├── gemini_http.gleam
│   ├── gemini_upload.gleam
│   ├── gemini_url.gleam
│   ├── historico_sqlite.gleam
│   ├── openrouter_http.gleam
│   ├── roteador_mensageiro.gleam
│   ├── spammer_sqlite.gleam
│   ├── sqlite_aux.gleam
│   ├── telegram_http.gleam
│   ├── telegram_webhook.gleam
│   ├── transacao_sqlite.gleam
│   ├── usuario_sqlite.gleam
│   ├── video_contexto_sqlite.gleam
│   ├── whatsmeow_http.gleam
│   └── whatsmeow_webhook.gleam
├── core/             # Pure business logic (Processor, Commands, Prompts, Anti-spam, Parsing)
│   ├── comando/
│   │   ├── catalogo.gleam
│   │   └── despachante.gleam
│   ├── prompt/
│   │   └── montador.gleam
│   ├── acessibilidade.gleam
│   ├── anti_spam.gleam
│   ├── autorizacao.gleam
│   ├── decisao_entrega.gleam
│   ├── extrator_html.gleam
│   ├── metricas_resumo.gleam
│   ├── privacidade.gleam
│   ├── processador.gleam
│   ├── telegram_html.gleam
│   ├── transcricao.gleam
│   └── validacao.gleam
├── dominio/          # Pure domain types
│   ├── acao.gleam
│   ├── config.gleam
│   ├── erro.gleam
│   ├── id_chat.gleam
│   ├── mensagem.gleam
│   ├── provedor.gleam
│   ├── provedores_config.gleam
│   ├── spammer.gleam
│   ├── texto_partes.gleam
│   ├── transacao.gleam
│   └── video_contexto.gleam
├── portas/           # Port interfaces (Records of functions)
│   ├── armazenamento_porta.gleam
│   ├── config_porta.gleam
│   ├── historico_porta.gleam
│   ├── ia_porta.gleam
│   ├── mensageiro_porta.gleam
│   ├── ponte_porta.gleam
│   ├── spammer_porta.gleam
│   ├── telegram_porta.gleam
│   ├── transacao_porta.gleam
│   ├── usuario_porta.gleam
│   └── video_contexto_porta.gleam
├── shell/            # Effectful orchestration layer (Executes Acao values, OTP Actors)
│   ├── tratador/
│   │   ├── admin.gleam
│   │   ├── base.gleam
│   │   ├── conversa.gleam
│   │   └── respostas_ia.gleam
│   ├── anti_spam.gleam
│   ├── arquivos_temporarios.gleam
│   ├── arvore_supervisao.gleam
│   ├── ator_vivo.gleam
│   ├── avisos_ia.gleam
│   ├── avisos_ponte.gleam
│   ├── cache_ia.gleam
│   ├── despachante_ia.gleam
│   ├── disjuntor.gleam
│   ├── entrega_auditada.gleam
│   ├── extrator_url.gleam
│   ├── fila_atrasadas.gleam
│   ├── fila_midia.gleam
│   ├── fila_offline.gleam
│   ├── ia_resiliente.gleam
│   ├── manutencao.gleam
│   ├── metricas.gleam
│   ├── receptor_telegram.gleam
│   ├── receptor_whatsapp.gleam
│   ├── saude.gleam
│   ├── seguranca_http.gleam
│   ├── sistema.gleam
│   ├── tarefa_isolada.gleam
│   └── tratador_mensagem.gleam
├── amelie_ffi.erl    # Erlang FFI (OS env, private media spool, multipart POST, ffprobe, BEAM)
└── amelie.gleam      # Entry point: Wires adapters -> ports and starts Mist HTTP server
whatsmeow-bridge/     # Go bridge for connecting to WhatsApp via whatsmeow
config/               # Configuration files (providers.yaml)
db/                   # SQLite database files
test/                 # Test suite (mirrors src/ structure)
```

## Building and Running

### Commands

- **Build:** `gleam build`
- **Test:** `gleam test`
- **Bridge Tests:** `cd whatsmeow-bridge && go test -race -count=1 ./...`
- **Run (Local):**
  ```bash
  BRIDGE_TOKEN=your_random_secret_at_least_32_chars GEMINI_API_KEY=your_key WHATSMEOW_URL=http://localhost:8080 DB_PATH=./db/amelie.sqlite PORT=4000 gleam run
  ```
- **Deployment (Docker):** `docker compose up -d --build` (starts both the Gleam app and the Go bridge in unified container)

### Environment Variables

| Variable | Default | Description |
|---|---|---|
| `BRIDGE_TOKEN` | `""` | **Required.** Shared random secret between Gleam and the bridge (at least 32 characters) |
| `BRIDGE_HOST` | `127.0.0.1` | Private bridge HTTP bind host |
| `MEDIA_TEMP_DIR` | `/tmp/amelie-media` | Private `0700` spool directory shared between Gleam and the bridge |
| `GEMINI_API_KEY` | `""` | Google Gemini API key (primary) |
| `OPENROUTER_API_KEY` | `""` | OpenRouter API key (alternative/fallback) |
| `TELEGRAM_BOT_TOKEN` | `""` | Telegram Bot API token (enables Telegram channel) |
| `TELEGRAM_SECRET_TOKEN` | `""` | Secret token to authenticate Telegram incoming webhook (optional) |
| `TELEGRAM_ADMIN_CHAT_ID` | `""` | Admin Telegram Chat ID for RBAC `/status`, `/reset_whatsapp`, `/parear` |
| `MOBILE_NUMBER` | `""` | Bot phone number for pairing code (optional) |
| `WHATSMEOW_URL` | `http://localhost:8080` | URL of the whatsmeow-bridge |
| `DB_PATH` | `/data/amelie.sqlite` | Path to the SQLite database |
| `BRIDGE_DB_PATH` | `/data/bridge/whatsapp.db` | Path to the WhatsApp session database |
| `PORT` | `4000` | HTTP server port |
| `BRIDGE_PORT` | `8080` | Internal bridge port |
| `OFFLINE_RETRY_INTERVAL_MS`| `30000` | Interval for retrying offline messages (ms) |

## Development Conventions

### Hexagonal Architecture Principles
- **Pure Core:** Logic in `core/` and `dominio/` must remain pure. No side effects, no external network or file IO.
- **Port-Based Dependency:** The shell and core interact with external systems exclusively through interfaces defined in `portas/`.
- **Multichannel Routing:** Messages from WhatsApp and Telegram use unified domain logic; `adaptadores/roteador_mensageiro` routes output actions to the respective adapter by chat ID prefix (`tg:` vs WhatsApp JID).
- **Acao Pattern:** The core never performs actions; it returns `List(Acao)` which prescribes what the shell should execute:
  - `GerarEEnviar(para, prompt)`: triggers AI generation and sends the response.
  - `EnviarResposta(para, corpo)`: sends canned or command output directly.
  - `EnfileirarMidia(chat_id, tipo)`: routes to concurrent OTP media workers.
  - `BuscarUrlEResponder(para, texto, url)`: fetches web page content before generating AI response.
  - Video links (YouTube, Instagram, TikTok) get `EnviarResposta` with `processador.aviso_link_video_desativado`; downloading them is disabled for SSRF protection.

### Workflow & Reliability
- **Non-blocking Webhooks:** Both `/webhook` (WhatsApp) and `/webhook/telegram` return `202 Accepted` immediately. Processing happens in an isolated process via `spawn_fn`.
- **Media Offloading via Temp Files:** Large incoming media (images, audio, video, documents, stickers) is saved by the bridge inside `MEDIA_TEMP_DIR` (`/tmp/amelie-media`, `0700` spool) as `amelie_midia_*` and read/deleted by the Gleam application via `shell/arquivos_temporarios` + `amelie_ffi`, eliminating Mist HTTP body overflow. Telegram media is downloaded asynchronously using Bot API `getFile`.
- **Deduplication & Transaction Audit:** Messages are tracked in the `transacoes` table to ensure at-most-once processing and retry tracking.
- **Message Age Filter:** Messages older than 48 hours are ignored to prevent responding to old history on startup.
- **Strict Telegram Privacy Filter:** Group chats in Telegram are categorically rejected (`chat.type != "private"`).
- **Async Media Queues:** Media processing is handled by dedicated OTP actors in `shell/fila_midia.gleam` (`imagem`, `audio`, `video`, `documento`, `sticker`).
- **Resilient AI Layer:** `shell/ia_resiliente.gleam` wraps provider calls with exponential backoff retry (up to 3 attempts), provider-specific circuit breaking (`shell/disjuntor.gleam`), and in-memory caching (`shell/cache_ia.gleam`).
- **Bridge Reliability & Self-Healing:**
  - HTTP server on `:8080` starts immediately before attempting WhatsApp connection, making `/health`, `/pair-phone` and `/reset-session` available even during disconnections.
  - Resetting sessions (`POST /reset-session`) recreates devices via `container.NewDevice()` and instantiates a clean `whatsmeow.Client`, avoiding `ErrDeviceDeleted`.
  - Pairing code timeout does not terminate the process (`log.Fatalf` removed).
  - Supervisor loop in `entrypoint.sh` restarts bridge automatically if killed.
  - Asynchronous retry with backoff (5 attempts) for event notifications to Gleam (`notifyGleamEvent`).
- **Consolidated Healthcheck:** `GET /health` aggregates status from SQLite, the whatsmeow bridge, Telegram, and BEAM runtime metrics (memory and process count).
- **Remote RBAC Administration:** Telegram admin (`TELEGRAM_ADMIN_CHAT_ID`) can query `/status` and manage session resets via `/reset_whatsapp` and `/parear <phone>`.

### Coding Style
- **Gleam Patterns:** Prefer `use` for monadic operations (Result, Option, Decoder).
- **JSON Decoding:** Use `gleam_json` decoders. Note that `sqlight` decoders use positional indexing (`decode.at([0], ...)`).
- **FFI:** Minimal Erlang FFI in `src/amelie_ffi.erl` (`get_env/1`, `now_ms/0`, private media spool validation/IO, `post_multipart_gemini/4`, `video_tem_audio/1`, BEAM metrics, atomics slots, and `spawn_monitor`), exposed exclusively via allowlisted modules (`shell/sistema`, `shell/arquivos_temporarios`, `shell/tarefa_isolada`, `shell/ator_vivo`, `adaptadores/gemini_upload`, `adaptadores/whatsmeow_webhook`). Pure logic and HTTP/crypto helpers live in Gleam (`core/`, `gleam/crypto`, `gleam/regexp`).

## Key Logic Paths

1. **Incoming Message:** `POST /webhook` or `POST /webhook/telegram` -> Decodes to `Webhook` -> Reads/downloads media -> Calls `tratador_mensagem.tratar`.
2. **Pure Decision:** `tratador_mensagem` fetches `Config` and `Historico` -> Calls `core/processador.processar` (Pure) -> Receives `List(Acao)`.
3. **Execution:** `tratador_mensagem` iterates over `Acao` list and executes each via relevant ports (`despachante_ia`, `roteador_mensageiro`, `historico`, `transacoes`).
