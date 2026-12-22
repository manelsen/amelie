# Deploy em Podman Pod rootless (`systemd --user`)

> **Nota:** este é o fluxo clássico (build local + units escritas à mão), mantido
> como fallback. Para instalar por imagens do GHCR com Quadlet, veja
> [`deploy/quadlet/README.md`](../quadlet/README.md).

Este arranjo separa o bridge Go (`amelie-bridge`) e a aplicação Gleam (`amelie-app`) em dois containers independentes dentro do mesmo Pod (`amelie-pod`):

- **Rede loopback compartilhada.** O bridge escuta em `127.0.0.1:8080` e o app Gleam em `127.0.0.1:4000`. Apenas `127.0.0.1:4001 -> 4000` é publicado no host.
- **Isolamento de bancos, segredos e binários.** `amelie-bridge` (~37 MB) acessa somente `db/bridge/` e `.env.bridge`. `amelie-app` acessa somente `db/app/` e `.env.app`. O único diretório compartilhado é `%t/amelie-media` (`$XDG_RUNTIME_DIR/amelie-media`, em RAM, permissão `0700`).
- **Deploys independentes.** Reiniciar ou reconstruir `amelie-app` não desconecta o WhatsApp em `amelie-bridge`.

## 1. Preparar arquivos de ambiente e diretórios

Crie `.env.bridge` e `.env.app` com permissão `0600` (ambos ignorados pelo Git):

```bash
# .env.bridge
BRIDGE_TOKEN=...
MOBILE_NUMBER=5531999990000

# .env.app
BRIDGE_TOKEN=...
MOBILE_NUMBER=5531999990000
GEMINI_API_KEY=...
TELEGRAM_BOT_TOKEN=...
TELEGRAM_ADMIN_CHAT_ID=...
MANUTENCAO_INTERVALO_MS=3600000
```

Organize os bancos sob posse do seu usuário (`--userns=keep-id`):

- `db/app/amelie.sqlite` (com `-wal` e `-shm`);
- `db/bridge/whatsapp.db` e `db/bridge/webhook_queue.db` (com `-wal` e `-shm`).

## 2. Construir as imagens

```bash
podman build --target bridge -t localhost/amelie-bridge:latest .
podman build --target app    -t localhost/amelie-app:latest .
```

## 3. Instalar e habilitar os serviços

```bash
mkdir -p ~/.config/systemd/user
cp deploy/podman/amelie-*.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now amelie-pod.service amelie-app.service amelie-bridge.service
loginctl enable-linger "$USER"
```

## 4. Operação no dia a dia

```bash
# Atualizar apenas o app Gleam (sem desconectar o WhatsApp)
podman build --target app -t localhost/amelie-app:latest .
systemctl --user restart amelie-app.service

# Atualizar apenas o bridge whatsmeow
podman build --target bridge -t localhost/amelie-bridge:latest .
systemctl --user restart amelie-bridge.service

# Logs dos dois containers sem linhas duplicadas
journalctl --user -t amelie-bridge -t amelie-app -f

# Logs de um container específico
podman logs -f --tail 50 amelie-bridge
podman logs -f --tail 50 amelie-app
```

Para múltiplas instâncias no mesmo host, auto-deploy seletivo e resolução de problemas, consulte [DEPLOYMENT.md](../../DEPLOYMENT.md).
