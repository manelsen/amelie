# Roadmap da Amélie

Atualizado em 8 de dezembro de 2026.

## Visão geral

A Amélie é uma assistente multimodal de acessibilidade escrita em Gleam sobre Erlang/OTP (BEAM), com ponte Go (`whatsmeow-bridge/`) para WhatsApp e integração nativa com a Bot API do Telegram.

O projeto mantém arquitetura hexagonal validada em CI (`test/arquitetura_test.gleam`): `dominio/` e `core/` puros, contratos em `portas/`, integrações em `adaptadores/`, coordenação de efeitos e atores OTP em `shell/` e FFI mínima em `src/amelie_ffi.erl`.

## Estado atual

### Fundação, domínio e arquitetura

- Domínio tipado para mensagens, ações, mídia, configuração, provedores, transações e `IdChat` opaco.
- Causas tipadas em `Erro` (`CausaComunicacao`, `CausaIA`, `CausaUpload`) sem classificação por substring.
- Guarda arquitetural em CI bloqueando vazamentos entre camadas e restringindo `@external` à lista explícita.

### IA, custo e resiliência

- Despachante multi-provedor: Google Gemini (`gemini-3.5-flash-lite` para mídias, `gemini-4-hydrogen` para texto e resumos) e OpenRouter.
- `instrucao_sistema` explícita mapeada para `system_instruction`, prefixo de 10 blocos recentes para cache implícito e registro de `usageMetadata` em log.
- Resumos de bloco (E3) em `serviceTier: "flex"` para `gemini-4-*` com fallback automático para `standard`.
- Cache em memória (SHA-256 com TTL e limite de entradas), retry exponencial seletivo e circuit breaker por provedor.

### WhatsApp, Telegram e mídia

- **WhatsApp (`whatsmeow-bridge/`):** envio e recebimento, citações, reações, suporte a LIDs, media retry, alinhamento ao protocolo WhatsApp Web, recuperação de histórico após reconexão, saída automática de grupos e atualização diária automatizada do `whatsmeow`.
- **Telegram (Bot API):** paridade multimodal completa via webhook autenticado e long polling supervisionado, com rejeição estrita de grupos.
- Filas OTP por tipo de mídia, isolamento de jobs (`tarefa_isolada`), fila serial para mensagens atrasadas, spool privado `0700` e `/fetch` com proteção contra SSRF.

### Persistência, segurança e operação

- SQLite em modo WAL com conexões separadas de leitura e escrita, auditoria transacional, deduplicação e fila offline supervisionada.
- Deploy em Podman Pod rootless (`systemd --user`) com dois containers isolados (`amelie-bridge` e `amelie-app`), bancos e segredos separados, suporte a múltiplas instâncias e auto-deploy seletivo.
- Container unificado mantido como target padrão (`all-in-one`) para Docker Compose.
- Endurecimento completo documentado em [SECURITY.md](SECURITY.md).

## Validação atual

- **623 testes Gleam** passando (`gleam format --check src test`, `gleam build --warnings-as-errors`, `gleam test`).
- **Ponte Go** validada com `gofmt`, `go vet ./...`, `go test -race -count=1 ./...` e `CGO_ENABLED=0 go build`.

## Próximas prioridades

### P0: observabilidade de SLO e custo

- [ ] Persistir séries históricas de latência ponta a ponta por tipo de mídia (recebimento, IA e entrega).
- [ ] Agregar métricas de erro e retentativa de IA, aberturas do disjuntor, taxa de acerto de cache implícito e custo estimado por mídia.
- [ ] Medir disponibilidade histórica (`uptime %`) de cada sessão do WhatsApp.

### P1: continuidade de canal e recuperação configurável

- [ ] Expor via variáveis de ambiente os parâmetros de recuperação de histórico (`HISTORY_RECOVERY_MAX_AGE_HOURS`, `HISTORY_RECOVERY_MAX_MESSAGES`, `HISTORY_RECOVERY_UNREAD_ONLY`, `HISTORY_RECOVERY_JITTER_MS`) e o limite de idade de mensagem no Gleam.
- [ ] Avaliar fallback automático para OpenRouter quando o circuito do Gemini permanecer aberto.
- [ ] Automatizar verificação periódica de backup e restauração do SQLite.

### P2: evolução de produto

- [ ] Avaliar modelos locais via Ollama para cenários específicos depois de consolidar observabilidade de custo e latência.
- [ ] Avaliar ferramentas e plugins com permissões e limites explícitos.
