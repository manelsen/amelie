# Deploy em Podman Pod rootless (`systemd --user`)

Este arranjo separa o bridge Go (`amelie-bridge`) e a aplicação Gleam (`amelie-app`) em dois containers independentes dentro do mesmo Pod (`amelie-pod`):

- **Rede compartilhada em `127.0.0.1`**: o bridge continua ouvindo em `127.0.0.1:8080` e o webhook Gleam em `127.0.0.1:4000` (sem `0.0.0.0`). Apenas `127.0.0.1:4001 -> 4000` é publicado no host.
- **Isolamento de bancos, segredos e binários**:
  - `amelie-bridge` (~25 MB Alpine) acessa somente `db/bridge/` e `.env.bridge` (`BRIDGE_TOKEN`, `MOBILE_NUMBER`), sem Erlang, `ffmpeg`, `python3` ou chaves de IA/Telegram.
  - `amelie-app` acessa somente `db/app/` e `.env.app` (`BRIDGE_TOKEN`, `GEMINI_API_KEY`, `TELEGRAM_*`, etc.), sem acesso a `whatsapp.db`.
  - O único diretório compartilhado é `%t/amelie-media` (`$XDG_RUNTIME_DIR/amelie-media`, `tmpfs` em RAM com permissão `0700`).
- **Deploys independentes**: reiniciar ou reconstruir `amelie-app` não derruba a sessão do WhatsApp em `amelie-bridge`, e atualizar `whatsmeow-bridge/` reconstroi apenas `localhost/amelie-bridge:latest`.

## 1. Preparar arquivos de ambiente e diretórios

Crie `.env.bridge` e `.env.app` (ambos `chmod 600` e ignorados pelo Git):

```bash
# .env.bridge
BRIDGE_TOKEN=...
MOBILE_NUMBER=...

# .env.app
BRIDGE_TOKEN=...
GEMINI_API_KEY=...
TELEGRAM_BOT_TOKEN=...
TELEGRAM_ADMIN_CHAT_ID=...
MANUTENCAO_INTERVALO_MS=...
```

Organize os bancos sob posse do seu usuário (`--userns=keep-id`):

- `db/app/amelie.sqlite` (+ `-wal` / `-shm`)
- `db/bridge/whatsapp.db` e `db/bridge/webhook_queue.db` (+ `-wal` / `-shm`)

## 2. Construir as imagens

```bash
podman build --target bridge -t localhost/amelie-bridge:latest .
podman build --target app    -t localhost/amelie-app:latest .
```

## 3. Instalar e habilitar os serviços `systemd --user`

```bash
mkdir -p ~/.config/systemd/user
cp deploy/podman/amelie-*.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now amelie-pod.service amelie-bridge.service amelie-app.service
```

Para garantir que os serviços sobrevivam após logout e subam no boot:

```bash
loginctl enable-linger "$USER"
```

## 4. Operação no dia a dia

```bash
# Reiniciar apenas o app Gleam (sem desconectar o WhatsApp)
podman build --target app -t localhost/amelie-app:latest .
systemctl --user restart amelie-app.service

# Atualizar apenas o bridge whatsmeow
podman build --target bridge -t localhost/amelie-bridge:latest .
systemctl --user restart amelie-bridge.service

# Logs
journalctl --user -u amelie-bridge.service -f
journalctl --user -u amelie-app.service -f
```
