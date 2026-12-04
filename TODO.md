# TODO: Paridade `amelie-legacy` -> `amelie`

> **Status:** Paridade funcional com o legado **concluída na release `v1.0.0`** (4 de dezembro de 2026). As evoluções futuras passam a ser acompanhadas em [`ROADMAP.md`](ROADMAP.md).

Este arquivo registra o histórico de paridade com o sistema legado (`manelsen/amelie-legacy`), o que foi vetado deliberadamente e os itens encerrados até a `v1.0.0`.

## Presentes na v1.0.0

- **Comandos:** `.ajuda`, `.resumo`, `.reset`, `.audio`, `.imagem`, `.video`, `.doc`, `.legenda`, `.longo`, `.curto`, `.cego`, `.modelo [provedor/modelo]`, além dos comandos administrativos via Telegram (`/status`, `/reset_whatsapp`, `/parear`, `/unban`, `/spammers`).
- **Processamento Multimodal (WhatsApp e Telegram):**
  - Texto em contexto de mídia e leitura limpa de links web públicos.
  - Imagem (descrição concisa e modo longo detalhado).
  - Áudio (transcrição via Gemini com sanitização de timestamps).
  - Vídeo (upload assíncrono na Gemini File API, polling, descrição, `.legenda` e follow-up com contexto temporário).
  - Documentos (leitura e resumo estruturado de boletos, contas, PDFs e arquivos textuais).
  - Figurinhas / Stickers (WebP estático, figurinhas animadas convertidas para MP4 via PIL/ffmpeg ou grade de quadros via `webpmux`/`dwebp`, além de fallback textual por metadados).
  - Links de vídeo (YouTube, Instagram, TikTok) recebem aviso pedindo o arquivo; download externo desativado por risco de SSRF.
- **Persistência SQLite (WAL com leitor/escritor separados):**
  - Configuração por chat com migração automática para `gemini-3.5-flash-lite`.
  - Histórico de turnos com limite configurável e compactação por `.resumo`.
  - Auditoria transacional de entregas (`transacoes`) para deduplicação e retry.
  - Registro de usuários, incidentes anti-spam (`incidentes_spam`) e contexto de vídeo (`video_contexto`).
- **Conectividade WhatsApp e Telegram:**
  - Ponte Go baseada no `whatsmeow` com pareamento via QR Code e Pairing Code, respostas citadas, reações, fila persistente e saída automática de grupos.
  - Telegram Bot API via webhook autenticado e long polling supervisionado, com rejeição estrita de grupos.
  - Tráfego de mídias grandes via spool privado `0700` (`MEDIA_TEMP_DIR`, padrão `/tmp/amelie-media`) e autenticação obrigatória por `BRIDGE_TOKEN`.
- **Resiliência e IA:**
  - Despachante multi-provedor (`gemini` e `openrouter`) com causas tipadas de `Erro`.
  - Retry exponencial seletivo, circuit breaker por provedor com contenção única em `SemiAberto` e cache em memória (SHA-256, TTL 1h, max 500).
  - Árvore de supervisão OTP completa, manutenção periódica e telemetria BEAM + disco.

---

## Histórico das Lacunas Mapeadas (Concluído)

### 1. Comandos do legado vetados via chat
- [x] ~~`.prompt`~~ — vetado no chat e `PromptPorta` removida na `v1.0.0` (0 usos em produção).
- [x] ~~`.config`~~ — vetado no chat.
- [x] ~~`.users`~~ — vetado no chat.
- [x] ~~`.filas`~~ — vetado no chat.

### 2. Configuração operacional
- [x] Seleção de `provedor` e `modelo` por comando com persistência (`.modelo provedor/modelo`, restrito ao admin).
- [x] Validação de provedores e modelos a partir de `config/providers.yaml`.
- [x] Migração automática de configurações legadas para `gemini-3.5-flash-lite`.

### 3. Resiliência de entrega
- [x] Ciclo de auditoria transacional completo (`shell/entrega_auditada.gleam`).
- [x] Fila offline periódica supervisionada para reenvio com limite de tentativas (`shell/fila_offline.gleam`).
- [x] Classificação tipada de erros de transporte e estruturados em todos os adaptadores HTTP.

### 4. UX, mídia e segurança
- [x] Resposta citando a mensagem original com fallback automático.
- [x] Extração e leitura segura de URLs via `/fetch` com DNS pinning e proteção SSRF (`shell/extrator_url.gleam` + `core/extrator_html.gleam`).
- [x] Suporte completo a figurinhas animadas com limites de concorrência/timeout e fallback de metadados.
- [x] Links de vídeo externo respondidos com aviso (download desativado por SSRF).

### 5. Resiliência de IA e proteção contra abuso
- [x] Retry com backoff exponencial seletivo (`shell/ia_resiliente.gleam`).
- [x] Circuit breaker por provedor com contenção única em `SemiAberto` (`shell/disjuntor.gleam`).
- [x] Cache de respostas em memória (`shell/cache_ia.gleam`).
- [x] Anti-spam progressivo na borda (token bucket, teto diário e quarentena em 3 níveis — `core/anti_spam.gleam` + `shell/anti_spam.gleam`).

### 6. Operação e manutenção
- [x] Manutenção periódica supervisionada (transações antigas, mídias órfãs e contextos de vídeo expirados).
- [x] Propagação de identificador de correlação (`trace_id`) nos logs.
- [x] Telemetria BEAM + disco, painel `/status` com RBAC e healthcheck consolidado (`GET /health`).
