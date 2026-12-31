# Changelog

Todas as mudanças relevantes da Amélie são registradas neste arquivo.

O formato segue [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e o projeto adota [Versionamento Semântico](https://semver.org/lang/pt-BR/).

## [Não lançado]

### Adicionado
- Deploy via Quadlet (`deploy/quadlet/`) com imagens do GHCR e validação estática na CI.
- Comando administrativo `/ban <chat_id>` (aliases `.ban`, `/banir`, `/bloquear`) com banimento permanente persistido na tabela `banimentos` do SQLite e remoção integrada ao `/unban` (#118).
- `Dockerfile` multi-target (`bridge`, `app` e `all-in-one` padrão), `entrypoint-bridge.sh`, `entrypoint-app.sh` e templates `systemd --user` em `deploy/podman/` para rodar em Podman Pod rootless com bancos, segredos e deploys isolados (#111, #112).
- `serviceTier: "flex"` nos resumos de bloco (E3) restrito a modelos `gemini-4-*`, com fallback automático para `standard` em falhas transitórias (#105, #106).
- `instrucao_sistema` explícita mapeada para `system_instruction` no Gemini, janela de 10 blocos recentes para cache implícito de prefixo e registro de `usageMetadata` em respostas HTTP 200 (#107, #108).
- Workflow diário `.github/workflows/update-whatsmeow.yml` para atualizar `go.mau.fi/whatsmeow` com testes e auto-merge (#101, #102, #113).
- Aviso ao usuário quando uma mídia excede 50 MiB ou falha no download (#97).
- `SECURITY.md` unificando política de segurança, isolamento em Podman Pod e histórico de auditoria (#114).

### Alterado
- Diálogo livre em texto para todos os usuários em conversas privadas, sem exigir mídia prévia no histórico.
- Alinhamento da ponte `whatsmeow-bridge` ao protocolo WhatsApp Web: `PresenceAvailable` ao conectar, `ChatPresencePaused` antes de `SendMessage`, pausas de leitura/reação, `MessageKey` de DM sem `Participant`, `DeviceProps` coerente e composing proporcional (#99, #103, #104).
- Logs detalhados da rotina periódica de manutenção rebaixados para `DEBUG`, mantendo um único resumo em `INFO` (#109, #110).
- `maxOutputTokens` dos resumos de bloco ampliado para 4096 (#93) e `tzdata` incluído na imagem final Alpine (#95).
- Documentação reescrita e consolidada em `README.md`, `DEPLOYMENT.md`, `AGENTS.md`, `SECURITY.md`, `ROADMAP.md` e `TODO.md`, com `CLAUDE.md` e `GEMINI.md` apontando para `AGENTS.md` (#114).

### Corrigido
- Configuração de thinking para modelos Gemini 3 (#91).

### Removido
- `SECURITY_FIXES.md` (absorvido por `SECURITY.md`) e `promptsantigos.md` (artefato legado de migração) (#114).

## [1.0.0] - 2026-12-04

Primeira release oficial estável da Amélie em Gleam/BEAM, após ~9 meses de operação contínua em produção no WhatsApp e no Telegram.

### Adicionado e consolidado
- **Multicanal com paridade multimodal.** Atendimento unificado em WhatsApp (ponte Go baseada em `whatsmeow`) e Telegram (Bot API via webhook autenticado e long polling supervisionado), com roteamento por `IdChat` opaco e atendimento estrito a conversas privadas.
- **Acessibilidade de mídia e leitura de tela.** Audiodescrição de imagens (`.curto`, `.longo`, `.cego`), transcrição de áudios sem timestamps, audiodescrição e legenda de vídeos (com follow-up em contexto temporário), resumo estruturado de documentos e PDFs, interpretação de stickers estáticos e animados e leitura limpa de páginas web públicas.
- **Arquitetura hexagonal e guarda em CI.** Separação de camadas (`dominio/`, `core/`, `portas/`, `adaptadores/`, `shell/`) com verificação automatizada em `test/arquitetura_test.gleam`.
- **Resiliência de IA e entrega.** Despachante multi-provedor (Google Gemini e OpenRouter), cache em memória, retry exponencial seletivo, circuit breaker por provedor, auditoria transacional em SQLite WAL, fila offline supervisionada, anti-spam progressivo e manutenção periódica.
- **Segurança e operação.** Autenticação via `BRIDGE_TOKEN`, mascaramento de PII em logs, spool privado `0700` (`MEDIA_TEMP_DIR`), `/fetch` com proteção SSRF, painel `/status` com RBAC no Telegram, healthcheck `GET /health` e container endurecido com `read_only`, `cap_drop: ALL` e `no-new-privileges`.
