# ROADMAP: Amélie Gleam

> **Versão 1.0.0** — atualizado em 4 de dezembro de 2026.

## Visão geral

A **Amélie** atingiu oficialmente a versão **1.0.0** após ~9 meses de operação contínua em produção. É uma assistente multimodal de acessibilidade escrita em Gleam sobre BEAM/Erlang, com ponte Go baseada em `whatsmeow` para WhatsApp e integração nativa com a Bot API do Telegram.

O projeto segue arquitetura hexagonal rigorosa validada em CI (`test/arquitetura_test.gleam`): domínio e core puros (`dominio/`, `core/`), contratos explícitos (`portas/`), integrações isoladas (`adaptadores/`), coordenação de efeitos e atores OTP (`shell/`) e FFI Erlang mínima (`src/amelie_ffi.erl`).

## Estado atual (v1.0.0)

### 1. Fundação, domínio e arquitetura ✅

- Domínio tipado para mensagens, ações, mídia, configuração, provedores, transações e `IdChat` opaco.
- Causas tipadas em `Erro` (`CausaComunicacao`, `CausaIA`, `CausaUpload`) e classificadores puros sem substring matching.
- Core funcional puro para validação, comandos, autorização (`Papel`), construção de prompts, extração HTML, conversão HTML do Telegram, transcrição, métricas resumidas, decisão de entrega e anti-spam.
- Guarda arquitetural automatizada em CI bloqueando vazamentos entre camadas e restringindo `@external` à lista explícita de 6 módulos.

### 2. IA e resiliência ✅

- Despachante para múltiplos provedores: Google Gemini (padrão `gemini-3.5-flash-lite`) e OpenRouter, com seleção restrita ao administrador.
- Processamento de texto (com contexto de mídia ou link), imagem, áudio, vídeo (incluindo follow-up), documentos e stickers.
- Upload multipart isolado em `adaptadores/gemini_upload.gleam` e polling pela Gemini File API.
- Cache de respostas em memória (SHA-256 com TTL e limite de entradas), retry seletivo com backoff exponencial e circuit breaker por provedor com contenção única em `SemiAberto`.
- Exclusão de arquivos remotos mantida fora de retry e circuit breaker por ser operação best-effort.

### 3. WhatsApp, Telegram e mídia ✅

- **WhatsApp (ponte Go `whatsmeow`)**: envio/recebimento, citações, reações, suporte a JIDs LID, media retry, stickers estáticos e animados (com limites de concorrência/timeout e fallback textual), recuperação de histórico após reconexão e saída automática de grupos.
- **Telegram (Bot API)**: paridade multimodal completa (fotos em alta resolução, voz/áudio, vídeos e documentos até 20 MB, stickers WebP/WebM, chat actions e reações compatíveis), operando via webhook autenticado e long polling supervisionado, com rejeição estrita de grupos.
- Filas OTP independentes por tipo de mídia com isolamento de jobs (`tarefa_isolada`), fila serial de mensagens atrasadas e spool privado `0700` (`MEDIA_TEMP_DIR`).
- Links de vídeo externo (YouTube, Instagram, TikTok) recebem aviso pedindo o arquivo; `/fetch` aplica DNS pinning e validações contra SSRF.

### 4. Persistência, segurança e operação ✅

- SQLite em modo WAL com conexões separadas de leitura e escrita, atomicidade via `RETURNING`, auditoria transacional de entregas, deduplicação e fila offline periódica supervisionada.
- Árvore de supervisão OTP (`OneForOne`) com envio seguro a atores nomeados (`ator_vivo`), limpeza periódica de transações antigas, mídias órfãs e contextos de vídeo expirados.
- Autenticação obrigatória entre Gleam e ponte Go via `BRIDGE_TOKEN` (>= 32 caracteres), anti-spam progressivo (token bucket, teto diário e quarentena em 3 níveis) e mascaramento de PII em logs.
- Healthcheck consolidado (`GET /health`) e administração remota com RBAC no Telegram (`/status`, `/reset_whatsapp`, `/parear`, `/unban`, `/spammers`).
- Dockerfile multi-stage, Docker Compose, volumes persistentes e guia operacional em `DEPLOYMENT.md`.

## Validação atual (v1.0.0)

- **547 testes Gleam** passando (`gleam format --check src test`, `gleam build --warnings-as-errors`, `gleam test`), cobrindo unidade, integração SQLite/Mist, ponta a ponta e guarda arquitetural.
- **Ponte Go** validada com `gofmt`, `go vet ./...`, `go test -count=1 -race ./...` e `go build ./...`.
- Suite determinística sem `process.sleep` frágeis de sincronização (barreiras síncronas na fila offline e relógio controlável injetável no circuit breaker).

## Próximas prioridades (pós-1.0.0 / v1.1+)

### P0 — Observabilidade de SLO e custo
- [ ] Persistir séries históricas de latência ponta a ponta por tipo de mídia (recebimento → IA → entrega).
- [ ] Registrar taxa de erro/retentativa da IA, aberturas do disjuntor, taxa de acerto de cache e estimativa de custo por mídia/provedor.
- [ ] Medir disponibilidade histórica (`uptime %`) da sessão do WhatsApp.

### P1 — Continuidade de canal e resiliência de provedor
- [ ] Avaliar fallback automático para OpenRouter quando o circuito do Gemini permanecer aberto.
- [ ] Reduzir a dependência concentrada em uma única sessão não-oficial do WhatsApp (incentivo ao canal oficial do Telegram e/ou avaliação da WhatsApp Business API oficial).
- [ ] Automatizar verificação periódica de backup e restauração do SQLite.

### P2 — Evolução de produto
- [ ] Avaliar modelos locais via Ollama para cenários específicos depois de consolidar observabilidade de custo e latência.
- [ ] Avaliar plugins/ferramentas com permissões e limites explícitos.
