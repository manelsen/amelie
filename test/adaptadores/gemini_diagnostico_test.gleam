import adaptadores/gemini_diagnostico
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should

pub fn bloqueio_por_seguranca_test() {
  let corpo =
    "{\"candidates\":[{\"finishReason\":\"SAFETY\",\"safetyRatings\":[]}]}"
  gemini_diagnostico.resumir_resposta_sem_texto(corpo)
  |> should.equal("finishReason=SAFETY, 61 bytes")
}

pub fn bloqueio_do_prompt_test() {
  let corpo = "{\"promptFeedback\":{\"blockReason\":\"OTHER\"}}"
  gemini_diagnostico.resumir_resposta_sem_texto(corpo)
  |> should.equal("blockReason=OTHER, 42 bytes")
}

pub fn formato_inesperado_test() {
  gemini_diagnostico.resumir_resposta_sem_texto("não é json")
  |> should.equal("formato inesperado, 12 bytes")
}

pub fn nunca_inclui_conteudo_test() {
  let segredo = "transcrição privada do áudio do usuário"
  let corpo =
    "{\"candidates\":[{\"finishReason\":\"MAX_TOKENS\",\"content\":{\"parts\":[{\"x\":\""
    <> segredo
    <> "\"}]}}]}"
  gemini_diagnostico.resumir_resposta_sem_texto(corpo)
  |> string.contains(segredo)
  |> should.be_false
}

pub fn motivos_de_bloqueio_do_candidato_test() {
  [
    "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII", "IMAGE_SAFETY",
    "IMAGE_PROHIBITED_CONTENT",
  ]
  |> list.each(fn(motivo) {
    { "{\"candidates\":[{\"finishReason\":\"" <> motivo <> "\"}]}" }
    |> gemini_diagnostico.motivo_bloqueio
    |> should.equal(Some("finishReason=" <> motivo))
  })
}

pub fn fim_normal_nao_e_bloqueio_test() {
  [
    "{\"candidates\":[{\"finishReason\":\"STOP\",\"content\":{\"parts\":[{\"text\":\"ok\"}]}}]}",
    "{\"candidates\":[{\"finishReason\":\"MAX_TOKENS\"}]}",
    "{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"ok\"}]}}]}",
    "não é json",
  ]
  |> list.each(fn(corpo) {
    gemini_diagnostico.motivo_bloqueio(corpo) |> should.equal(None)
  })
}

pub fn prompt_bloqueado_e_bloqueio_test() {
  "{\"promptFeedback\":{\"blockReason\":\"PROHIBITED_CONTENT\"}}"
  |> gemini_diagnostico.motivo_bloqueio
  |> should.equal(Some("blockReason=PROHIBITED_CONTENT"))
  "{\"promptFeedback\":{\"blockReason\":\"OTHER\"}}"
  |> gemini_diagnostico.motivo_bloqueio
  |> should.equal(Some("blockReason=OTHER"))
}

pub fn resumir_erro_http_estruturado_test() {
  let corpo =
    "{\"error\":{\"code\":400,\"message\":\"Request contains an invalid argument.\",\"status\":\"INVALID_ARGUMENT\"}}"
  gemini_diagnostico.resumir_erro_http(corpo)
  |> should.equal("INVALID_ARGUMENT: Request contains an invalid argument.")
}

pub fn resumir_erro_http_trunca_mensagem_longa_test() {
  let msg_longa = string.repeat("a", 250)
  let corpo =
    "{\"error\":{\"status\":\"INVALID_ARGUMENT\",\"message\":\""
    <> msg_longa
    <> "\"}}"
  let resumo = gemini_diagnostico.resumir_erro_http(corpo)
  resumo
  |> should.equal("INVALID_ARGUMENT: " <> string.repeat("a", 160))
}

pub fn resumir_erro_http_nao_vaza_corpo_nao_estruturado_test() {
  let segredo = "conteudo sensivel fora de json"
  let resumo = gemini_diagnostico.resumir_erro_http(segredo)
  resumo |> string.contains(segredo) |> should.be_false
  resumo |> should.equal("corpo não estruturado, 30 bytes")
}
