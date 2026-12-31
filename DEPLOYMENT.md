# Deployment da Amélie

Este guia cobre o deploy em produção com Podman Pod rootless (recomendado), o deploy local com Docker Compose, a referência de variáveis de ambiente, o pareamento do WhatsApp, backups e resolução de problemas.

## Estrutura do repositório

| Caminho | Função |
|---|---|
| `src/` | Aplicação Gleam (`dominio/`, `core/`, `portas/`, `adaptadores/`, `shell/`) |
| `whatsmeow-bridge/` | Ponte Go para o protocolo WhatsApp (`whatsmeow`) |
| `config/providers.yaml` | Catálogo de provedores e modelos de IA |
| `Dockerfile` | Build multi-target: `bridge`, `app` e `all-in-one` (padrão) |
| `entrypoint-bridge.sh` | Entrypoint dedicado do container `bridge` |
| `entrypoint-app.sh` | Entrypoint dedicado do container `app` |
| `entrypoint.sh` | Entrypoint unificado do target `all-in-one` |
| `deploy/podman/` | Templates `systemd --user` clássicos para Podman Pod rootless (fallback/build local) |
| `deploy/quadlet/` | Quadlets (`systemd --user` nativo) usando imagens do GHCR — ver [`deploy/quadlet/README.md`](deploy/quadlet/README.md) |
| `docker-compose.yml` | Serviço unificado para Docker Compose |
| `.env.example` | Modelo de variáveis de ambiente |

## Deploy recomendado: Podman Pod rootless

O arranjo em Podman Pod separa o bridge Go (`amelie-bridge`, ~37 MB) e a aplicação Gleam (`amelie-app`, ~306 MB) dentro do mesmo Pod (`amelie-pod`):

- ambos compartilham `127.0.0.1` no Pod, mantendo o bridge em `127.0.0.1:8080` sem expor `0.0.0.0`;
- apenas `127.0.0.1:4001 -> 4000` é publicado no host;
- `amelie-bridge` acessa apenas `db/bridge/` e `.env.bridge`, sem `ffmpeg`, `python3`, Erlang ou chaves de IA;
- `amelie-app` acessa apenas `db/app/` e `.env.app`, sem acesso a `whatsapp.db`;
- o único diretório compartilhado é `%t/amelie-media` (`$XDG_RUNTIME_DIR/amelie-media`, em RAM, permissão `0700`);
- reiniciar ou reconstruir `amelie-app` não desconecta a sessão do WhatsApp;
- atualizar `whatsmeow-bridge/` recompila apenas `localhost/amelie-bridge:latest`.

### Pré-requisitos

- Podman rootless com `crun` e `pasta` (ou `slirp4netns`).
- `/etc/subuid` e `/etc/subgid` configurados para o usuário.
- Linger habilitado para que os serviços `systemd --user` sobrevivam ao logout e iniciem no boot:

```bash
loginctl enable-linger "$USER"
```

### 1. Preparar arquivos de ambiente e diretórios

Gere um segredo aleatório para `BRIDGE_TOKEN`:

```bash
openssl rand -hex 32
```

Crie `.env.bridge` e `.env.app` na raiz do repositório com permissão `0600` (ambos estão no `.gitignore`):

```bash
# .env.bridge
BRIDGE_TOKEN=<segredo_de_64_hex>
MOBILE_NUMBER=5531999990000
```

```bash
# .env.app
BRIDGE_TOKEN=<mesmo_segredo_de_64_hex>
MOBILE_NUMBER=5531999990000
GEMINI_API_KEY=<chave_gemini>
TELEGRAM_BOT_TOKEN=<token_botfather>
TELEGRAM_ADMIN_CHAT_ID=<seu_chat_id>
MANUTENCAO_INTERVALO_MS=3600000
```

`MOBILE_NUMBER` aparece nos dois arquivos porque o bridge usa o número no pareamento inicial e o `amelie-app` usa como padrão no comando `/parear`.

Crie os diretórios de dados sob posse do seu usuário (exigido por `--userns=keep-id`):

```bash
mkdir -p db/app db/bridge
chmod 600 .env.bridge .env.app
```

### 2. Construir as duas imagens

```bash
podman build --target bridge -t localhost/amelie-bridge:latest .
podman build --target app    -t localhost/amelie-app:latest .
```

### 3. Instalar e iniciar as units `systemd --user`

```bash
mkdir -p ~/.config/systemd/user
cp deploy/podman/amelie-pod.service \
   deploy/podman/amelie-bridge.service \
   deploy/podman/amelie-app.service \
   ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now amelie-pod.service amelie-app.service amelie-bridge.service
```

### 4. Operação diária no Podman

```bash
# Acompanhar logs dos dois containers sem linhas duplicadas
journalctl --user -t amelie-bridge -t amelie-app -f

# Acompanhar apenas um container
podman logs -f --tail 50 amelie-bridge
podman logs -f --tail 50 amelie-app

# Atualizar apenas o app Gleam (sem desconectar o WhatsApp)
podman build --target app -t localhost/amelie-app:latest .
systemctl --user restart amelie-app.service

# Atualizar apenas o bridge whatsmeow
podman build --target bridge -t localhost/amelie-bridge:latest .
systemctl --user restart amelie-bridge.service
```

### Múltiplas instâncias no mesmo host

Você pode rodar mais de uma instância da Amélie no mesmo host reutilizando as mesmas imagens locais (`localhost/amelie-bridge:latest` e `localhost/amelie-app:latest`). Cada instância precisa de:

1. um diretório próprio fora do Git (por exemplo, `~/amelie-2/`) contendo `.env.bridge`, `.env.app`, `db/app/` e `db/bridge/`;
2. um `BRIDGE_TOKEN` próprio, o segundo `MOBILE_NUMBER` e o segundo `TELEGRAM_BOT_TOKEN`;
3. um Pod próprio (por exemplo, `amelie2-pod`) publicando outra porta de loopback no host (`127.0.0.1:4002:4000`) e spool próprio (`%t/amelie2-media`, `0700`);
4. units `amelie2-pod.service`, `amelie2-bridge.service` e `amelie2-app.service` em `~/.config/systemd/user/`.

As portas internas `127.0.0.1:8080` e `127.0.0.1:4000` ficam isoladas dentro de cada Pod e não colidem.

### Auto-deploy seletivo

Para automatizar deploys quando `origin/master` avançar, inspecione `git diff --name-only "$local_sha" "$remote_sha"` antes de construir:

- se houver mudança em `whatsmeow-bridge/`, `Dockerfile` ou `entrypoint-bridge.sh`, reconstrua `--target bridge` e reinicie `amelie-bridge.service`;
- se houver mudança em `src/`, `config/`, `gleam.toml`, `manifest.toml`, `Dockerfile` ou `entrypoint-app.sh`, reconstrua `--target app` e reinicie `amelie-app.service`;
- se o diff alterar apenas documentação, atualize o repositório sem reiniciar containers.

## Deploy com Quadlet (imagens do GHCR)

Alternativa ao build local: os Quadlets em `deploy/quadlet/` geram as mesmas
units (`amelie-pod`, `amelie-app`, `amelie-bridge`) diretamente pelo systemd,
com `Image=ghcr.io/manelsen/...` — sem `podman build` e sem `podman tag`.
Requer Podman >= 5.0 (`.pod` e `Pod=`). Os arquivos assumem o repositório em
`~/amelie` (`%h/amelie`); ajuste os caminhos se o clone estiver em outro lugar.

```bash
mkdir -p ~/amelie/db/app ~/amelie/db/bridge ~/.config/containers/systemd
cp deploy/quadlet/*.pod deploy/quadlet/*.container ~/.config/containers/systemd/
systemctl --user daemon-reload
systemctl --user cat amelie-app.service      # confere o ExecStart gerado
systemctl --user start amelie-pod.service    # sobe pod + app + bridge
loginctl enable-linger "$USER"
```

O `Image=` usa `:latest`: para atualizar, preserve a imagem anterior como
`rollback` antes do `podman pull`, valide o deploy e só depois descarte a
imagem antiga. Fixe em `sha-<commit>` se quiser deploy reprodutível. Reinicie
um container por vez enquanto o outro mantém o pod vivo; para os dois juntos,
use `systemctl --user restart amelie-pod.service` (o pod usa
`--exit-policy stop`). O `AutoUpdate=registry` fica comentado no arquivo e
depende do `podman-auto-update.timer` e de linger. Diagnóstico, atualização,
rollback e fallback para as units clássicas estão em
[`deploy/quadlet/README.md`](deploy/quadlet/README.md).

## Deploy alternativo: Docker Compose

O stage final padrão do `Dockerfile` (`all-in-one`) mantém compatibilidade com o container unificado:

```bash
cp .env.example .env
openssl rand -hex 32
# Edite .env com BRIDGE_TOKEN, GEMINI_API_KEY e TELEGRAM_ADMIN_CHAT_ID
docker compose up -d --build
```

Comandos úteis no Compose:

```bash
docker compose logs -f
docker compose restart
docker compose down
docker compose up -d --build
```

Para conferir o endurecimento do container unificado, execute:

```bash
sh test/container_hardening_test.sh
```

## Conectar o WhatsApp

- **Pairing Code.** Defina `MOBILE_NUMBER` com DDI, DDD e nono dígito (exemplo: `5531999990000`). O código de 8 caracteres chega pelo Telegram para `TELEGRAM_ADMIN_CHAT_ID` e não aparece nos logs. Sem Telegram, defina temporariamente `PAIRING_CODE_IN_LOG=1` durante o pareamento e remova a variável depois.
- **QR Code.** Deixe `MOBILE_NUMBER` vazio e escaneie o QR exibido nos logs do bridge em **WhatsApp > Aparelhos conectados > Conectar um aparelho**.

Para evitar adições indesejadas em grupos, configure no celular do bot **Configurações > Privacidade > Grupos > Meus contatos**. Mesmo que seja adicionada a um grupo, a Amélie sai automaticamente sem processar mensagens.

## Variáveis de ambiente

| Variável | Padrão | Descrição |
|---|---|---|
| `GEMINI_API_KEY` | Obrigatória | Chave da Google Gemini API |
| `OPENROUTER_API_KEY` | Vazia | Chave OpenRouter para modelos alternativos |
| `TELEGRAM_BOT_TOKEN` | Vazia | Token do bot criado com `@BotFather` |
| `TELEGRAM_SECRET_TOKEN` | Vazia | Segredo para webhook Telegram; vazio fecha o endpoint HTTP e mantém o polling ativo |
| `TELEGRAM_ADMIN_CHAT_ID` | Vazia | ID do administrador no Telegram para comandos remotos e alertas |
| `BRIDGE_TOKEN` | Obrigatória | Segredo aleatório com pelo menos 32 caracteres, idêntico no bridge e no app |
| `MOBILE_NUMBER` | Vazia | Número completo para Pairing Code (vazio ativa QR Code) |
| `PAIRING_CODE_IN_LOG` | Vazia | `1` imprime o código de pareamento no log (use só sem Telegram) |
| `DB_PATH` | `/data/amelie.sqlite` | Caminho do SQLite da aplicação Gleam |
| `BRIDGE_DB_PATH` | `/data/bridge/whatsapp.db` | Caminho do SQLite da sessão WhatsApp |
| `PORT` | `4000` | Porta HTTP interna do app Gleam (mapeada em `127.0.0.1:4001` no host) |
| `BRIDGE_PORT` | `8080` | Porta HTTP interna do bridge whatsmeow |
| `BRIDGE_HOST` | `127.0.0.1` | Interface de escuta do bridge (mantenha em loopback) |
| `MEDIA_TEMP_DIR` | `/tmp/amelie-media` | Diretório `0700` compartilhado entre bridge e app (no Podman: `/run/amelie-media`) |
| `MANUTENCAO_INTERVALO_MS` | `3600000` | Intervalo de limpeza periódica em milissegundos |
| `OFFLINE_RETRY_INTERVAL_MS` | `30000` | Intervalo de reenvio da fila offline em milissegundos |
| `OUTBOUND_MIN_INTERVAL_MS` | `2000` | Intervalo mínimo entre envios de saída no bridge |
| `OUTBOUND_MAX_JITTER_MS` | `1500` | Jitter aleatório máximo no envio de saída do bridge |
| `OUTBOUND_COMPOSING_MS` | `1500` | Pausa base de estado "digitando" antes de enviar |

`WHATSMEOW_URL` e `GLEAM_URL` são configurados automaticamente pelos entrypoints e pelas units do Podman.

## Healthcheck e administração remota

`GET /health` sem cabeçalho de autenticação retorna apenas o status agregado (`ok`, `degraded` ou `error`). Para obter o diagnóstico completo (SQLite, sessão WhatsApp, Telegram e métricas BEAM), envie `X-Amelie-Bridge-Token`:

```bash
curl -s -H "X-Amelie-Bridge-Token: $BRIDGE_TOKEN" http://127.0.0.1:4001/health
```

No Telegram, o administrador configurado em `TELEGRAM_ADMIN_CHAT_ID` dispõe de `/status`, `/reset_whatsapp`, `/parear <numero>`, `/ban <chat_id>`, `/unban <chat_id>` e `/spammers` em conversa privada.

## Backup e restauração

SQLite opera em modo WAL (`-wal` e `-shm` ficam ao lado do `.sqlite`). Para garantir um backup consistente, pare os containers antes de copiar os arquivos:

```bash
systemctl --user stop amelie-app.service amelie-bridge.service
cp -a db/ ~/amelie-db-backup-$(date +%Y%m%d)
chmod 700 ~/amelie-db-backup-$(date +%Y%m%d)
systemctl --user start amelie-app.service amelie-bridge.service
```

Para restaurar, pare os serviços, substitua `db/` mantendo a posse do seu usuário (`micelio:micelio`) e suba novamente os serviços.

## Resolução de problemas

1. **Sessão desconectada ou erro 401 (`whatsapp_logged_out`).** Envie `/reset_whatsapp` no Telegram ou pare `amelie-bridge.service`, remova `db/bridge/whatsapp.db*` e inicie o serviço novamente para parear.
2. **Falha de DNS em downloads de mídia (`a.whatsapp.net`).** Tanto `amelie-pod.service` quanto `docker-compose.yml` mapeiam `a.whatsapp.net:57.144.249.32` para contornar falhas de resolução MMS em determinados provedores.
3. **Permissão negada em `/data` ao migrar do Docker para Podman.** O container unificado do Docker cria arquivos sob o UID interno do usuário `amelie`. Pare o container Docker e transfira a posse para o seu UID (`1000:1000`) com um container descartável antes de subir o Podman:
   ```bash
   docker run --rm -v "$PWD/db:/data" alpine chown -R "$(id -u):$(id -g)" /data
   ```
4. **Links de vídeos externos.** Downloads por `yt-dlp` estão desativados por segurança. Oriente o usuário a enviar o arquivo de vídeo diretamente.
