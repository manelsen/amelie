#!/usr/bin/env python3
"""Valida os templates de deploy Quadlet e a documentação relacionada.

Não sobe containers: confere os contratos de configuração, caminhos e
endurecimento que não podem regredir. Roda na CI para pegar divergências entre
os arquivos Quadlet, as units clássicas e a documentação.
"""

from pathlib import Path
import sys

RAIZ = Path(__file__).resolve().parent.parent
QUADLET = RAIZ / "deploy" / "quadlet"
PODMAN_DEPLOY = RAIZ / "deploy" / "podman"

falhas: list[str] = []


def checar(condicao: bool, mensagem: str) -> None:
    if not condicao:
        falhas.append(mensagem)


def parse_unit(caminho: Path) -> dict[str, list[tuple[str, str]]]:
    secoes: dict[str, list[tuple[str, str]]] = {}
    secao = ""
    for numero, bruta in enumerate(
        caminho.read_text(encoding="utf-8").splitlines(), start=1
    ):
        linha = bruta.strip()
        if not linha or linha.startswith("#"):
            continue
        if linha.startswith("[") and linha.endswith("]"):
            secao = linha[1:-1]
            secoes.setdefault(secao, [])
            continue
        if "=" not in linha:
            falhas.append(
                f"{caminho.relative_to(RAIZ)}:{numero}: linha sem '=': {bruta}"
            )
            continue
        chave, valor = linha.split("=", 1)
        secoes.setdefault(secao, []).append((chave.strip(), valor.strip()))
    return secoes


def valores(
    unit: dict[str, list[tuple[str, str]]], secao: str, chave: str
) -> list[str]:
    return [valor for nome, valor in unit.get(secao, []) if nome == chave]


def um_valor(
    unit: dict[str, list[tuple[str, str]]], secao: str, chave: str, arquivo: str
) -> str | None:
    encontrados = valores(unit, secao, chave)
    checar(
        len(encontrados) == 1,
        f"{arquivo}: {secao}.{chave} deve aparecer 1 vez (achei {len(encontrados)})",
    )
    return encontrados[0] if encontrados else None


def ambiente(unit: dict[str, list[tuple[str, str]]], arquivo: str) -> dict[str, str]:
    resultado: dict[str, str] = {}
    for item in valores(unit, "Container", "Environment"):
        if "=" not in item:
            falhas.append(f"{arquivo}: Environment inválido: {item}")
            continue
        chave, valor = item.split("=", 1)
        resultado[chave] = valor
    return resultado


def exigir_ambiente(
    env: dict[str, str], esperado: dict[str, str], arquivo: str
) -> None:
    for chave, valor in esperado.items():
        checar(
            env.get(chave) == valor,
            f"{arquivo}: Environment {chave}={env.get(chave)!r}, esperado {valor!r}",
        )


def validar_pod() -> None:
    arquivo = "deploy/quadlet/amelie.pod"
    caminho = RAIZ / arquivo
    checar(caminho.is_file(), f"{arquivo}: arquivo ausente")
    if not caminho.is_file():
        return
    unit = parse_unit(caminho)

    checar(
        um_valor(unit, "Pod", "PodName", arquivo) == "amelie-pod",
        f"{arquivo}: PodName deve ser amelie-pod",
    )
    portas = valores(unit, "Pod", "PublishPort")
    checar(
        portas == ["127.0.0.1:4001:4000"],
        f"{arquivo}: PublishPort deve publicar só 127.0.0.1:4001:4000 (achei {portas})",
    )
    checar(
        "a.whatsapp.net:57.144.249.32" in valores(unit, "Pod", "AddHost"),
        f"{arquivo}: falta AddHost de a.whatsapp.net",
    )
    checar(
        um_valor(unit, "Pod", "UserNS", arquivo) == "keep-id",
        f"{arquivo}: UserNS deve ser keep-id",
    )
    checar(
        um_valor(unit, "Service", "ExecStartPre", arquivo)
        == "/bin/mkdir -p -m 0700 %t/amelie-media",
        f"{arquivo}: spool %t/amelie-media deve ser criado com 0700",
    )
    checar(
        um_valor(unit, "Install", "WantedBy", arquivo) == "default.target",
        f"{arquivo}: [Install] WantedBy deve ser default.target",
    )


def validar_container_app() -> None:
    arquivo = "deploy/quadlet/amelie-app.container"
    caminho = RAIZ / arquivo
    checar(caminho.is_file(), f"{arquivo}: arquivo ausente")
    if not caminho.is_file():
        return
    unit = parse_unit(caminho)

    checar(
        um_valor(unit, "Container", "Image", arquivo)
        == "ghcr.io/manelsen/amelie-app:latest",
        f"{arquivo}: imagem deve vir do GHCR",
    )
    checar(
        um_valor(unit, "Container", "Pod", arquivo) == "amelie.pod",
        f"{arquivo}: Pod deve apontar para amelie.pod",
    )
    for chave, esperado in (
        ("ReadOnly", "true"),
        ("DropCapability", "ALL"),
        ("NoNewPrivileges", "true"),
        ("StopTimeout", "20"),
    ):
        checar(
            um_valor(unit, "Container", chave, arquivo) == esperado,
            f"{arquivo}: {chave} deve ser {esperado}",
        )

    tmpfs = valores(unit, "Container", "Tmpfs")
    checar(
        len(tmpfs) == 1
        and tmpfs[0].startswith("/tmp:")
        and "mode=1777" in tmpfs[0]
        and "size=1g" in tmpfs[0],
        f"{arquivo}: Tmpfs de /tmp deve ter mode=1777 e size=1g (achei {tmpfs})",
    )

    exigir_ambiente(
        ambiente(unit, arquivo),
        {
            "TZ": "America/Sao_Paulo",
            "DB_PATH": "/data/amelie.sqlite",
            "ERL_CRASH_DUMP": "/tmp/erl_crash.dump",
            "WHATSMEOW_URL": "http://127.0.0.1:8080",
            "MEDIA_TEMP_DIR": "/run/amelie-media",
        },
        arquivo,
    )
    checar(
        valores(unit, "Container", "EnvironmentFile") == ["%h/amelie/.env.app"],
        f"{arquivo}: EnvironmentFile deve apontar para %h/amelie/.env.app",
    )
    volumes = valores(unit, "Container", "Volume")
    for esperado in (
        "%h/amelie/db/app:/data:rw",
        "%t/amelie-media:/run/amelie-media:rw",
    ):
        checar(esperado in volumes, f"{arquivo}: volume ausente: {esperado}")
    checar(
        "amelie-pod.service" in " ".join(valores(unit, "Unit", "After")),
        f"{arquivo}: deve ordenar depois de amelie-pod.service",
    )
    checar(
        "amelie-bridge.service" in " ".join(valores(unit, "Unit", "After")),
        f"{arquivo}: deve ordenar depois de amelie-bridge.service",
    )
    checar(
        um_valor(unit, "Install", "WantedBy", arquivo) == "default.target",
        f"{arquivo}: WantedBy deve ser default.target",
    )
    bruto = caminho.read_text(encoding="utf-8")
    checar(
        not any(
            linha.strip().startswith("AutoUpdate=")
            for linha in bruto.splitlines()
        ),
        f"{arquivo}: AutoUpdate deve ficar desabilitado por padrão",
    )
    checar(
        "# AutoUpdate=registry" in bruto,
        f"{arquivo}: documentar AutoUpdate=registry comentado",
    )


def validar_container_bridge() -> None:
    arquivo = "deploy/quadlet/amelie-bridge.container"
    caminho = RAIZ / arquivo
    checar(caminho.is_file(), f"{arquivo}: arquivo ausente")
    if not caminho.is_file():
        return
    unit = parse_unit(caminho)

    checar(
        um_valor(unit, "Container", "Image", arquivo)
        == "ghcr.io/manelsen/amelie-bridge:latest",
        f"{arquivo}: imagem deve vir do GHCR",
    )
    checar(
        um_valor(unit, "Container", "Pod", arquivo) == "amelie.pod",
        f"{arquivo}: Pod deve apontar para amelie.pod",
    )
    for chave, esperado in (
        ("ReadOnly", "true"),
        ("DropCapability", "ALL"),
        ("NoNewPrivileges", "true"),
        ("StopTimeout", "15"),
    ):
        checar(
            um_valor(unit, "Container", chave, arquivo) == esperado,
            f"{arquivo}: {chave} deve ser {esperado}",
        )

    tmpfs = valores(unit, "Container", "Tmpfs")
    checar(
        len(tmpfs) == 1
        and tmpfs[0].startswith("/tmp:")
        and "mode=1777" in tmpfs[0]
        and "size=256m" in tmpfs[0],
        f"{arquivo}: Tmpfs de /tmp deve ter mode=1777 e size=256m (achei {tmpfs})",
    )

    exigir_ambiente(
        ambiente(unit, arquivo),
        {
            "TZ": "America/Sao_Paulo",
            "BRIDGE_DB_PATH": "/data/bridge/whatsapp.db",
            "BRIDGE_HOST": "127.0.0.1",
            "BRIDGE_PORT": "8080",
            "GLEAM_URL": "http://127.0.0.1:4000/webhook",
            "MEDIA_TEMP_DIR": "/run/amelie-media",
        },
        arquivo,
    )
    checar(
        valores(unit, "Container", "EnvironmentFile") == ["%h/amelie/.env.bridge"],
        f"{arquivo}: EnvironmentFile deve apontar para %h/amelie/.env.bridge",
    )
    volumes = valores(unit, "Container", "Volume")
    for esperado in (
        "%h/amelie/db/bridge:/data/bridge:rw",
        "%t/amelie-media:/run/amelie-media:rw",
    ):
        checar(esperado in volumes, f"{arquivo}: volume ausente: {esperado}")
    checar(
        "amelie-pod.service" in " ".join(valores(unit, "Unit", "After")),
        f"{arquivo}: deve ordenar depois de amelie-pod.service",
    )
    checar(
        um_valor(unit, "Install", "WantedBy", arquivo) == "default.target",
        f"{arquivo}: WantedBy deve ser default.target",
    )
    bruto = caminho.read_text(encoding="utf-8")
    checar(
        not any(
            linha.strip().startswith("AutoUpdate=")
            for linha in bruto.splitlines()
        ),
        f"{arquivo}: AutoUpdate deve ficar desabilitado por padrão",
    )
    checar(
        "# AutoUpdate=registry" in bruto,
        f"{arquivo}: documentar AutoUpdate=registry comentado",
    )


def validar_caminhos() -> None:
    for caminho in sorted((RAIZ / "deploy").rglob("*")):
        if not caminho.is_file():
            continue
        texto = caminho.read_text(encoding="utf-8")
        checar(
            "%h/git/amelie" not in texto and "~/git/amelie" not in texto,
            f"{caminho.relative_to(RAIZ)}: caminho antigo de git/amelie não deve permanecer",
        )


def validar_documentacao() -> None:
    quadlet_readme = (QUADLET / "README.md").read_text(encoding="utf-8")
    for esperado in (
        "Podman >= 5.0",
        "~/amelie",
        "rollback",
        "AutoUpdate=registry",
        "podman-auto-update.timer",
        "enable-linger",
    ):
        checar(
            esperado in quadlet_readme,
            f"deploy/quadlet/README.md: falta referência a {esperado!r}",
        )
    checar(
        "Podman >= 4.4" not in quadlet_readme,
        "deploy/quadlet/README.md: requisito antigo Podman >= 4.4 ainda presente",
    )
    checar(
        "podman image prune -f" not in quadlet_readme,
        "deploy/quadlet/README.md: não apague a imagem anterior antes de validar o deploy",
    )

    deployment = (RAIZ / "DEPLOYMENT.md").read_text(encoding="utf-8")
    checar(
        "Podman >= 5.0" in deployment,
        "DEPLOYMENT.md: seção Quadlet deve exigir Podman >= 5.0",
    )
    checar(
        "Podman >= 4.4" not in deployment,
        "DEPLOYMENT.md: requisito antigo Podman >= 4.4 ainda presente",
    )

    changelog = (RAIZ / "CHANGELOG.md").read_text(encoding="utf-8")
    checar(
        "Quadlet" in changelog,
        "CHANGELOG.md: registrar a adição do deploy via Quadlet",
    )


def validar_classicos() -> None:
    for caminho in sorted(PODMAN_DEPLOY.glob("*.service")):
        texto = caminho.read_text(encoding="utf-8")
        if caminho.name in {"amelie-app.service", "amelie-bridge.service"}:
            checar(
                "%h/amelie/" in texto,
                f"{caminho.relative_to(RAIZ)}: devem usar %h/amelie/",
            )


validar_pod()
validar_container_app()
validar_container_bridge()
validar_caminhos()
validar_documentacao()
validar_classicos()

if falhas:
    print(f"{len(falhas)} falha(s) na validação do deploy Quadlet:")
    for falha in falhas:
        print(f"- {falha}")
    sys.exit(1)

print("OK: templates Quadlet e documentação de deploy consistentes")
