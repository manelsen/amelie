# TODO: paridade histórica com `amelie-legacy`

> Paridade funcional com o legado concluída na release `v1.0.0` (4 de dezembro de 2026). Para prioridades atuais, consulte [ROADMAP.md](ROADMAP.md).

Este arquivo registra o encerramento da migração a partir de `manelsen/amelie-legacy` e os comandos legados deliberadamente vetados.

## Entregue na `v1.0.0`

- **Comandos:** `.ajuda`, `.resumo`, `.reset`, `.audio`, `.imagem`, `.video`, `.doc`, `.legenda`, `.longo`, `.curto`, `.cego`, `.modelo [provedor/modelo]`, mais administração remota no Telegram (`/status`, `/reset_whatsapp`, `/parear`, `/unban`, `/spammers`).
- **Processamento multimodal (WhatsApp e Telegram):** texto em contexto de mídia, leitura de links públicos via `/fetch`, audiodescrição de imagens, transcrição de áudios, audiodescrição e legenda de vídeos com follow-up, leitura de PDFs e documentos, interpretação de stickers estáticos e animados.
- **Persistência SQLite WAL:** configuração por chat, histórico com compactação por `.resumo`, auditoria transacional (`transacoes`), anti-spam (`incidentes_spam`) e contexto temporário de vídeo (`video_contexto`).
- **Resiliência e operação:** retry seletivo, circuit breaker por provedor, cache em memória, fila offline supervisionada, manutenção periódica, `trace_id` nos logs e healthcheck `GET /health`.

## Comandos do legado vetados via chat

- [x] `.prompt` (vetado no chat; `PromptPorta` removida na `v1.0.0`).
- [x] `.config` (vetado no chat).
- [x] `.users` (vetado no chat).
- [x] `.filas` (vetado no chat).

## Lacunas da migração encerradas

- [x] Seleção de provedor e modelo validada contra `config/providers.yaml` (restrita ao admin).
- [x] Ciclo de auditoria transacional e fila offline periódica supervisionada.
- [x] Respostas citando a mensagem original com fallback.
- [x] Extração segura de URLs via `/fetch` com proteção SSRF e desativação de `yt-dlp`.
- [x] Figurinhas animadas com limites de concorrência, timeout e fallback de metadados.
- [x] Anti-spam progressivo na borda (token bucket, teto diário e quarentena em 3 níveis).
