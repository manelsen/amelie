# Changelog

Todas as mudanças relevantes da Amélie são registradas neste arquivo.

O formato segue [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e o projeto adota [Versionamento Semântico](https://semver.org/lang/pt-BR/).

## [1.0.0] - 2026-12-04

Primeira release oficial estável da **Amélie** em Gleam/BEAM, após ~9 meses de operação contínua em produção no WhatsApp e no Telegram.

### Adicionado e consolidado
- **Multicanal com paridade multimodal**: atendimento unificado em **WhatsApp** (ponte Go baseada em `whatsmeow`) e **Telegram** (Bot API via webhook autenticado e long polling supervisionado), com roteamento por `IdChat` opaco e atendimento estrito a conversas privadas.
- **Acessibilidade de mídia e leitura de tela (TTS)**:
  - Audiodescrição de imagens (`.curto`, `.longo`, `.cego`), transcrição de áudios com remoção de timestamps, audiodescrição/transcrição de vídeos (incluindo perguntas de follow-up com contexto temporário e `.legenda`), análise estruturada de documentos/PDFs (boletos, contas, contratos), interpretação de stickers estáticos e animados (WebP/WebM) e extração limpa de páginas web públicas.
  - Sanitização de saída para sintetizadores de voz (`TalkBack`, `VoiceOver`, `NVDA`, `JAWS`), respostas citando a mensagem original e compactação de histórico com `.resumo`.
- **Arquitetura Hexagonal e Resiliência OTP**:
  - Núcleo funcional puro em `dominio/` e `core/` com guarda arquitetural automatizada em CI (`test/arquitetura_test.gleam`) e FFI Erlang reduzida ao mínimo essencial (`src/amelie_ffi.erl`).
  - Árvore de supervisão OTP (`OneForOne`) cobrindo circuit breakers, caches de IA, métricas (com histórico de memória e disco), filas de mídia por tipo, fila de mensagens atrasadas, fila offline periódica, manutenção, anti-spam e poller do Telegram.
  - Circuit breaker por provedor com contenção única em `SemiAberto`, retry seletivo guiado por causas tipadas em `Erro`, cache SHA-256 com TTL e isolamento de jobs de mídia (`tarefa_isolada`).
  - Persistência SQLite em modo WAL com conexões separadas de leitura e escrita, atomicidade via `RETURNING`, auditoria transacional de entregas e reenvio automático na fila offline.
- **Segurança e Operação**:
  - Autenticação obrigatória entre Gleam e ponte Go via `BRIDGE_TOKEN` (>= 32 caracteres) e spool privado `0700` (`MEDIA_TEMP_DIR`).
  - Proteção contra SSRF no `/fetch` (DNS pinning, validação de redirecionamentos e limites de tempo/tamanho) e links de vídeo externo desativados por segurança.
  - Anti-spam progressivo (token bucket, teto diário, carência de rajadas de álbum e quarentena em 3 níveis) e mascaramento de identificadores pessoais em logs.
  - Healthcheck consolidado (`GET /health`) e administração remota com RBAC no Telegram (`/status`, `/reset_whatsapp`, `/parear`, `/unban`, `/spammers`, `.modelo provedor/modelo`).

### Validação
- **547 testes Gleam** (`gleam format --check`, `gleam build --warnings-as-errors`, `gleam test`), cobrindo unidade, integração SQLite/Mist, ponta a ponta e regras arquiteturais.
- **Ponte Go** validada com `gofmt`, `go vet`, `go test -count=1 -race ./...` e `go build ./...`.
