# Deploy com Quadlet (systemd nativo, imagens do GHCR)

Os arquivos desta pasta substituem as units clássicas de `deploy/podman/` por
Quadlets do Podman. Requer **Podman >= 5.0** para `.pod` e `Pod=`; o
`podman-user-generator` precisa estar instalado pelo pacote da distro (o
tarball estático do Podman não traz o gerador nem o timer de autoatualização).

O systemd gera e gerencia `amelie-pod.service`, `amelie-app.service` e
`amelie-bridge.service` a partir de:

| Arquivo | Gera | Papel |
|---|---|---|
| `amelie.pod` | `amelie-pod.service` | Pod com rede loopback compartilhada e spool `%t/amelie-media` (0700) |
| `amelie-app.container` | `amelie-app.service` | Aplicação Gleam |
| `amelie-bridge.container` | `amelie-bridge.service` | Ponte whatsmeow |

Diferente das units clássicas, as imagens vêm do GHCR (`ghcr.io/manelsen/...`)
— não é preciso `podman build` nem `podman tag`. O `Image=` usa `:latest`; para
um deploy reprodutível, troque a tag por `sha-<commit>`.

Os arquivos assumem o repositório em `~/amelie` (`%h/amelie`). Se o clone
estiver em outro diretório, ajuste `EnvironmentFile` e `Volume` nos dois
`.container`.

## Instalação

Crie os diretórios de dados e de Quadlets, copie os arquivos e suba o serviço:

```bash
mkdir -p ~/amelie/db/app ~/amelie/db/bridge ~/.config/containers/systemd
cp deploy/quadlet/amelie.pod \
   deploy/quadlet/amelie-app.container \
   deploy/quadlet/amelie-bridge.container \
   ~/.config/containers/systemd/

systemctl --user daemon-reload
systemctl --user cat amelie-app.service        # confere o ExecStart gerado
systemctl --user start amelie-pod.service      # sobe o pod e os dois containers
loginctl enable-linger "$USER"                 # sobrevive a logout e reboot
```

As units geradas já trazem `WantedBy=default.target` (o generator cria os
links em `default.target.wants`); não use `systemctl --user enable` — o status
esperado de `is-enabled` é `generated`. Pré-requisitos iguais aos do deploy
clássico: Podman rootless, `.env.app`/`.env.bridge` em `~/amelie/` com
permissão `0600`, diretórios `db/app` e `db/bridge` existentes e
`loginctl enable-linger "$USER"`.

## Atualização e rollback

O fluxo seguro preserva a imagem anterior antes de baixar a nova:

```bash
# app
podman tag ghcr.io/manelsen/amelie-app:latest ghcr.io/manelsen/amelie-app:rollback
podman pull ghcr.io/manelsen/amelie-app:latest
systemctl --user restart amelie-app.service          # não desconecta o WhatsApp

# quando houver versão nova do bridge:
podman tag ghcr.io/manelsen/amelie-bridge:latest ghcr.io/manelsen/amelie-bridge:rollback
podman pull ghcr.io/manelsen/amelie-bridge:latest
systemctl --user restart amelie-bridge.service
```

Valide com `curl -s http://127.0.0.1:4001/health` (e o diagnóstico autenticado)
antes de descartar a imagem antiga. Evite apagar as imagens de rollback
automaticamente; só faça limpeza depois de confirmar que o deploy está estável.

Se a nova imagem quebrar, o rollback é voltar a tag `:latest` para a imagem
preservada e reiniciar o container:

```bash
podman tag ghcr.io/manelsen/amelie-app:rollback ghcr.io/manelsen/amelie-app:latest
systemctl --user restart amelie-app.service
```

Alternativa mais reproduzível: fixe `Image=ghcr.io/manelsen/amelie-app:sha-<commit>`
no `.container` e reinicie o serviço. O GHCR publica `sha-<commit>` para cada
push no `master`.

> **Reinício do pod:** reinicie um container por vez (o outro mantém o pod
> ativo). Para atualizar os dois juntos, use
> `systemctl --user restart amelie-pod.service`: o pod é criado com
> `--exit-policy stop`, então quando o último container para o pod também para,
> e os containers não conseguem subir sozinhos por causa das dependências do
> Quadlet.

## Autoatualização opcional

O `AutoUpdate=registry` fica comentado nos dois `.container` por padrão. Para
ativar:

```bash
# descomente AutoUpdate=registry em amelie-app.container e amelie-bridge.container
systemctl --user daemon-reload
systemctl --user enable --now podman-auto-update.timer
loginctl enable-linger "$USER"
systemctl --user list-timers --all | grep podman-auto-update
```

O timer e o gerador só existem quando o Podman é instalado pelo pacote da
distro; confirme que `podman-auto-update.timer` aparece em
`systemctl --user list-timers --all`. Sem o timer, `AutoUpdate=registry` não
faz nada. Após a atualização automática, valide o `/health`; se a imagem nova
falhar, use o rollback acima.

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
