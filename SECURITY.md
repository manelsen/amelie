# Segurança da Amélie

Este documento descreve a política de reporte de vulnerabilidades, a arquitetura atual de isolamento e o registro histórico das correções de segurança aplicadas ao projeto.

## Reporte de vulnerabilidades

Não abra issues públicas para falhas de segurança exploráveis. Reporte o problema de forma privada ao mantenedor do repositório incluindo passos de reprodução, impacto estimado e versão afetada.

## Arquitetura atual de segurança

### Isolamento em Podman Pod rootless

Em produção, o bridge Go (`amelie-bridge`) e a aplicação Gleam (`amelie-app`) rodam sem privilégios de root (`--userns=keep-id`) em dois containers separados no mesmo Pod:

- sistema de arquivos raiz somente leitura (`--read-only`), todas as capabilities removidas (`--cap-drop=ALL`) e `--security-opt=no-new-privileges:true`;
- comunicação interna via `127.0.0.1` no Pod, sem expor o bridge em `0.0.0.0`; no host apenas `127.0.0.1:4001` é publicado;
- bancos SQLite isolados em diretórios distintos (`db/bridge` para o bridge e `db/app` para o app);
- segredos isolados em `.env.bridge` e `.env.app` (`chmod 600`): o bridge não recebe `GEMINI_API_KEY` nem `TELEGRAM_BOT_TOKEN`, e o app não acessa `whatsapp.db`;
- parsers de mídia (`ffmpeg`, Python/Pillow, `libwebp-tools`) existem apenas na imagem `app`, nunca na imagem `bridge`.

### Autenticação e fronteiras HTTP

- `BRIDGE_TOKEN` obrigatório (mínimo 32 caracteres aleatórios) validado via `X-Amelie-Bridge-Token` em todas as rotas do bridge e nos webhooks internos `/webhook` e `/webhook/bridge-event`.
- `GET /health` sem autenticação retorna apenas status agregado (`ok`, `degraded` ou `error`); detalhes internos exigem `X-Amelie-Bridge-Token`.
- Webhook do Telegram exige `TELEGRAM_SECRET_TOKEN`. Quando vazio, o endpoint HTTP fica fechado e apenas o long polling opera.
- Comandos administrativos no Telegram (`/status`, `/reset_whatsapp`, `/parear`, `/ban`, `/unban`, `/spammers`) exigem `TELEGRAM_ADMIN_CHAT_ID` configurado e correspondência exata de remetente e chat em conversa privada.

### Mídia, SSRF e injeção

- **Spool privado de mídia (`MEDIA_TEMP_DIR`).** Diretório com permissão estrita `0700`, sem symlinks ou hard links, nomes aleatórios e teto de 50 MiB por arquivo, validado na escrita (bridge) e na leitura (Gleam/Erlang).
- **Leitura de URLs (`/fetch`).** Executada pelo bridge com validação de IP público no `DialContext` e a cada redirecionamento, sem segunda resolução DNS, apenas HTTP/HTTPS em portas padrão, TLS verificado, limite de 1 MiB e timeout de 15s.
- **Downloads externos desativados.** `yt-dlp` foi removido da imagem por abrir conexões que escapam da validação da URL inicial.
- **Execução segura de `ffprobe`.** Invocado diretamente por vetor de argumentos com protocolo `file:`, sem shell intermediário.
- **Separação de prompt de sistema.** `instrucao_sistema` é passada explicitamente até `system_instruction` na API Gemini, evitando injeção via divisão heurística de texto.
- **Privacidade em logs e grupos.** Identificadores de usuários são mascarados em log (`privacidade.mascarar` e `maskID`), códigos de pareamento não aparecem no log por padrão e grupos são rejeitados em ambos os canais.

## Histórico de auditoria de segurança

Base auditada originalmente: `bcdb5dfd632a6c7a01929f8c0ab43a3a93c72693`.

| Problema identificado | Correção aplicada | Evidência de regressão |
|---|---|---|
| Webhooks permitiam forjar mensagens e eventos sem credenciais | Segredo obrigatório entre bridge e Gleam; webhook Telegram fechado quando não configurado; POST obrigatório | Testes HTTP reais: 401 sem credenciais, 405 para método indevido, 200/202 para envelopes legítimos |
| Endpoints do bridge permitiam enviar mensagens, parear e resetar sessão sem autenticação | Autenticação em todas as rotas; escuta local por padrão; pareamento somente por POST; limites de corpo e tempo | Testes Go de todas as rotas, envio autenticado e rejeição de redirecionamento |
| `caminho_temp` permitia ler e apagar arquivos arbitrários | Diretório privado `0700`, nomes restritos, arquivos regulares sem links, limite de 50 MiB, validação antes de aceitar e antes de ler | Testes de caminho externo, `..`, symlink e hard link |
| Nome de arquivo chegava ao shell em `video_tem_audio` | `ffprobe` executado diretamente com vetor de argumentos, protocolo de arquivo, limite de saída e timeout | Reprodução local deixa de executar comando injetado |
| URLs de mensagens podiam alcançar serviços internos | Busca pelo bridge com validação de IP na conexão, sem segunda resolução DNS, verificação em cada redirecionamento, portas padrão, TLS, limite de 1 MiB e 15s | Testes IPv4/IPv6, loopback, rede privada, metadados de nuvem, DNS misto e redirecionamento |
| Extratores de vídeos podiam abrir conexões fora da validação | Download por `yt-dlp` desativado e removido da imagem; resposta orienta envio do arquivo | Testes do processador confirmam apenas aviso ao usuário |
| Cache podia reutilizar resposta baseada em histórico privado diferente | Chave estrutural inclui prompt, histórico completo com papéis e modelo | Teste com duas conversas e mesmo prompt devolve respostas isoladas |
| Temporários internos usavam timestamp ou ID externo no nome | Nomes aleatórios, criação exclusiva, diretório `0700` e arquivo `0600` | Teste verifica nomes distintos e permissões |
| Administrador padrão embutido e autorização por chat ou remetente | Sem administrador implícito; exige ID configurado, remetente e chat correspondentes em conversa privada | Testes de remetente divergente, chat divergente, grupo e ausência de configuração |

## Verificação de segurança

```bash
gleam test
python3 test/security_http_test.py
sh test/container_hardening_test.sh
(cd whatsmeow-bridge && go test -race -count=1 ./...)
```
