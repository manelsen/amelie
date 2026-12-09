// Acesso ao sistema: relógio, variáveis de ambiente, processos avulsos,
// métricas BEAM e FFIs isoladas do shell. Único ponto do shell que declara
// essas FFIs; os demais módulos importam daqui.

import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import gleam/erlang/process
import gleam/int
import gleam/option.{type Option}
import gleam/result
import gleam/string
import logging

/// URL da ponte whatsmeow quando WHATSMEOW_URL não está definida.
pub const url_ponte_padrao = "http://localhost:8080"

@external(erlang, "amelie_ffi", "ensure_applications_started")
pub fn garantir_aplicacoes_iniciadas() -> Nil

@external(erlang, "amelie_ffi", "now_ms")
pub fn agora_ms() -> Int

pub fn agora_s() -> Int {
  agora_ms() / 1000
}

// `dot_env_ffi:get_env` usa `list_to_binary` sobre a lista retornada por
// `os:getenv/1`, o que falha com `badarg` para codepoints UTF-8 > 255.
// Mantemos `amelie_ffi:get_env` para decodificar Unicode corretamente.
@external(erlang, "amelie_ffi", "get_env")
pub fn ler_env(nome: String) -> Result(String, Nil)

pub fn ler_env_ou(nome: String, padrao: String) -> String {
  ler_env(nome) |> result.unwrap(or: padrao)
}

/// Chat do admin no Telegram; `None` se `TELEGRAM_ADMIN_CHAT_ID` estiver
/// vazio ou não for um número.
pub fn admin_chat_id() -> Option(IdChat) {
  ler_env_ou("TELEGRAM_ADMIN_CHAT_ID", "")
  |> int.parse
  |> result.map(id_chat.telegram)
  |> option.from_result
}

pub fn url_ponte() -> String {
  ler_env_ou("WHATSMEOW_URL", url_ponte_padrao)
}

@external(erlang, "amelie_ffi", "memoria_total_mb")
pub fn memoria_total_mb() -> Int

@external(erlang, "amelie_ffi", "memoria_processos_mb")
pub fn memoria_processos_mb() -> Int

@external(erlang, "amelie_ffi", "contagem_processos")
pub fn contagem_processos() -> Int

@external(erlang, "amelie_ffi", "video_tem_audio")
pub fn video_tem_audio(caminho: String) -> Bool

/// Semáforo isolado por instância para controle de concorrência/vagas.
pub type Vagas

/// Cria um contador isolado com limite `maximo`.
@external(erlang, "amelie_ffi", "criar_vagas")
pub fn criar_vagas(maximo: Int) -> Vagas

/// Reserva uma vaga se ainda couber no limite; quem reservou devolve com
/// `liberar_vaga`.
@external(erlang, "amelie_ffi", "reservar_vaga")
pub fn reservar_vaga(vagas: Vagas) -> Bool

@external(erlang, "amelie_ffi", "liberar_vaga")
pub fn liberar_vaga(vagas: Vagas) -> Nil

/// Adquire trava exclusiva em memória para `chave` (retorna `False` se já ocupada).
@external(erlang, "amelie_ffi", "adquirir_trava")
pub fn adquirir_trava(chave: String) -> Bool

/// Libera a trava associada a `chave`.
@external(erlang, "amelie_ffi", "liberar_trava")
pub fn liberar_trava(chave: String) -> Nil

/// Registra o número efetivamente logado na sessão do WhatsApp (vindo de `/health`).
@external(erlang, "amelie_ffi", "definir_telefone_sessao")
pub fn definir_telefone_sessao(tel: String) -> Nil

/// Limpa o número de sessão conhecido (ex.: desconexão, reset ou novo pareamento).
@external(erlang, "amelie_ffi", "limpar_telefone_sessao")
pub fn limpar_telefone_sessao() -> Nil

/// Devolve o número efetivamente logado na sessão do WhatsApp, quando conhecido.
@external(erlang, "amelie_ffi", "obter_telefone_sessao")
pub fn obter_telefone_sessao() -> Option(String)

pub fn disparar(tarefa: fn() -> a) -> Nil {
  process.spawn_unlinked(tarefa)
  Nil
}

/// Efeito acessório: a falha não interrompe o fluxo, mas fica no log.
pub fn registrar_falha(resultado: Result(a, Erro), contexto: String) -> Nil {
  case resultado {
    Ok(_) -> Nil
    Error(e) ->
      logging.log(logging.Warning, contexto <> ": " <> erro.descricao(e))
  }
}

/// Converte o valor de `LOG_LEVEL` no nível correspondente; valores vazios ou
/// desconhecidos caem em `Info`.
pub fn parsear_nivel_log(valor: String) -> logging.LogLevel {
  case string.lowercase(string.trim(valor)) {
    "debug" -> logging.Debug
    "info" -> logging.Info
    "warn" | "warning" -> logging.Warning
    "error" -> logging.Error
    _ -> logging.Info
  }
}

/// Instala o tratador de sinais (`SIGTERM`/`SIGINT`) na BEAM para permitir
/// encerramento ordenado antes do `init:stop/0`.
@external(erlang, "amelie_ffi", "instalar_tratador_sinais")
pub fn instalar_tratador_sinais() -> Nil

/// Bloqueia o processo atual até receber `SIGTERM` ou `SIGINT`.
@external(erlang, "amelie_ffi", "aguardar_sinal_encerramento")
pub fn aguardar_sinal_encerramento() -> String

/// Encerra ordenadamente um processo ou supervisor OTP com `shutdown`,
/// aguardando até `timeout_ms` antes de forçar `kill`.
@external(erlang, "amelie_ffi", "encerrar_processo")
pub fn encerrar_processo(pid: process.Pid, timeout_ms: Int) -> Result(Nil, Nil)

/// Para o `inets` (`httpc`) para fechar conexões TLS pendentes antes de `ssl`.
@external(erlang, "amelie_ffi", "parar_clientes_http")
pub fn parar_clientes_http() -> Nil

/// Encerra a VM BEAM ordenadamente com código de saída 0.
@external(erlang, "amelie_ffi", "encerrar_vm")
pub fn encerrar_vm() -> Nil
