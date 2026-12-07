// Diagnóstico de respostas do Gemini sem texto. Puro — não faz IO.
//
// O log não pode carregar o corpo da resposta: ele pode conter transcrição
// ou descrição da mídia do usuário. Só o motivo e o tamanho vão ao log.

import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

/// Resume, para log, por que uma resposta do Gemini não trouxe texto, sem
/// incluir o conteúdo. Ex.: `finishReason=SAFETY, 812 bytes`.
pub fn resumir_resposta_sem_texto(json_str: String) -> String {
  motivo(json_str)
  <> ", "
  <> int.to_string(string.byte_size(json_str))
  <> " bytes"
}

fn motivo(json_str: String) -> String {
  let decoder_finish =
    decode.at(
      ["candidates"],
      decode.list(decode.at(["finishReason"], decode.string)),
    )
  let decoder_block =
    decode.at(["promptFeedback", "blockReason"], decode.string)
  case json.parse(json_str, decoder_finish) {
    Ok([motivo, ..]) -> "finishReason=" <> motivo
    _ ->
      case json.parse(json_str, decoder_block) {
        Ok(motivo) -> "blockReason=" <> motivo
        Error(_) -> "formato inesperado"
      }
  }
}

/// `finishReason` de um candidato cortado pelo filtro de conteúdo. Fora da
/// lista ficam os fins normais (STOP, MAX_TOKENS) e os que não tratam de
/// conteúdo impróprio (RECITATION, LANGUAGE, OTHER...).
const fins_por_bloqueio = [
  "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII", "IMAGE_SAFETY",
  "IMAGE_PROHIBITED_CONTENT",
]

/// Motivo pelo qual o Gemini bloqueou o pedido ou a resposta, se bloqueou:
/// um `finishReason` de bloqueio no primeiro candidato ou qualquer
/// `promptFeedback.blockReason` (o prompt inteiro foi recusado). Só o
/// motivo, nunca o conteúdo.
pub fn motivo_bloqueio(json_str: String) -> Option(String) {
  let decoder_finish =
    decode.at(
      ["candidates"],
      decode.list(decode.optional_field(
        "finishReason",
        "",
        decode.string,
        decode.success,
      )),
    )
  let decoder_block =
    decode.at(["promptFeedback", "blockReason"], decode.string)
  case json.parse(json_str, decoder_block) {
    Ok(motivo) -> Some("blockReason=" <> motivo)
    Error(_) ->
      case json.parse(json_str, decoder_finish) {
        Ok([motivo, ..]) ->
          case list.contains(fins_por_bloqueio, motivo) {
            True -> Some("finishReason=" <> motivo)
            False -> None
          }
        _ -> None
      }
  }
}

/// Resume, para log, o corpo de uma resposta HTTP de erro (!= 200) do Gemini,
/// extraindo apenas `error.status` e `error.message` (truncada em 160 chars).
/// Se o corpo não for um JSON de erro estruturado, nunca o inclui no log.
pub fn resumir_erro_http(json_str: String) -> String {
  let erro_decoder = {
    use status <- decode.optional_field("status", "", decode.string)
    use message <- decode.optional_field("message", "", decode.string)
    decode.success(#(string.trim(status), string.trim(message)))
  }
  let decoder = decode.at(["error"], erro_decoder)
  case json.parse(json_str, decoder) {
    Ok(#("", "")) -> corpo_nao_estruturado(json_str)
    Ok(#(status, "")) -> status
    Ok(#("", msg)) -> string.slice(msg, 0, 160)
    Ok(#(status, msg)) -> status <> ": " <> string.slice(msg, 0, 160)
    Error(_) -> corpo_nao_estruturado(json_str)
  }
}

fn corpo_nao_estruturado(json_str: String) -> String {
  "corpo não estruturado, "
  <> int.to_string(string.byte_size(json_str))
  <> " bytes"
}
