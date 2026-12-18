# Deploy com Quadlet (systemd nativo, imagens do GHCR)

Os arquivos desta pasta substituem as units clássicas de `deploy/podman/` por
Quadlets do Podman (requer Podman >= 4.4; validado no 5.7). O systemd gera e
gerencia `amelie-pod.service`, `amelie-app.service` e `amelie-bridge.service` a
partir de:

| Arquivo | Gera | Papel |
|---|---|---|
| `amelie.pod` | `amelie-pod.service` | Pod com rede loopback compartilhada e spool `%t/amelie-media` (0700) |
| `amelie-app.container` | `amelie-app.service` | Aplicação Gleam |
| `amelie-bridge.container` | `amelie-bridge.service` | Ponte whatsmeow |

Diferente das units clássicas, as imagens vêm do GHCR (`ghcr.io/manelsen/...`)
— não é preciso `podman build` nem `podman tag`. O `Image=` usa `:latest`; para
um deploy reprodutível, troque a tag por `sha-<commit>`.

## Instalação

```bash
mkdir -p ~/.config/containers/systemd
cp deploy/quadlet/amelie.pod \
   deploy/quadlet/amelie-app.container \
   deploy/quadlet/amelie-bridge.container \
   ~/.config/containers/systemd/

systemctl --user daemon-reload
systemctl --user cat amelie-app.service        # confere o ExecStart gerado
systemctl --user start amelie-pod.service      # sobe o pod e os dois containers
```

As units geradas já trazem `WantedBy=default.target` (o generator cria os
links em `default.target.wants`); não use `systemctl --user enable` — o status
esperado de `is-enabled` é `generated`. Pré-requisitos iguais aos do deploy
clássico: Podman rootless, `.env.app`/`.env.bridge` em `~/git/amelie/`
(ou ajuste `%h/git/amelie` nos `.container`), `db/app`, `db/bridge` e
`loginctl enable-linger "$USER"`.

## Atualização

```bash
podman pull ghcr.io/manelsen/amelie-app:latest
systemctl --user restart amelie-app.service          # não desconecta o WhatsApp

# quando houver versão nova do bridge:
podman pull ghcr.io/manelsen/amelie-bridge:latest
systemctl --user restart amelie-bridge.service

podman image prune -f    # remove a imagem antiga que ficou sem tag
```

> **Reinício do pod:** reinicie um container por vez (o outro mantém o pod
> ativo). Para atualizar os dois juntos, use
> `systemctl --user restart amelie-pod.service`: o pod é criado com
> `--exit-policy stop`, então quando o último container para o pod também para,
> e os containers não conseguem subir sozinhos por causa do `BindsTo`.

Para autoatualização via `:latest`, descomente `AutoUpdate=registry` no
`.container` (e faça o mesmo no bridge) e habilite o timer:

```bash
systemctl --user enable --now podman-auto-update.timer
```

## Diagnóstico

```bash
systemctl --user cat amelie-app.service                 # unit gerada (ExecStart completo)
QUADLET_UNIT_DIRS="$PWD/deploy/quadlet" \
  /usr/libexec/podman/quadlet -dryrun -user -v           # valida sem aplicar
systemctl --user status amelie-pod.service amelie-app.service amelie-bridge.service
journalctl --user -t amelie-bridge -t amelie-app -f
curl -s http://127.0.0.1:4001/health
```

Chave inválida aparece no `daemon-reload` (a unit não é gerada); `journalctl
--user -b | grep -i quadlet` mostra o erro. `systemd-analyze --user verify`
não enxerga units de generator em `/run/user/*/systemd/generator`; use
`systemctl --user cat` como validação principal.

## Fallback para as units clássicas

As units clássicas continuam em `deploy/podman/`. Para voltar:

```bash
systemctl --user stop amelie-pod.service amelie-app.service amelie-bridge.service
rm -f ~/.config/containers/systemd/amelie.pod \
      ~/.config/containers/systemd/amelie-app.container \
      ~/.config/containers/systemd/amelie-bridge.container
cp deploy/podman/amelie-*.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now amelie-pod.service amelie-app.service amelie-bridge.service
```
