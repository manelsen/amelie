import adaptadores/gemini_http
import dominio/erro
import gleam/erlang/process
import gleeunit/should
import shell/ia_resiliente

pub fn junta_todas_as_partes_de_texto_test() {
  "{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Olá, \"},{\"text\":\"mundo.\"}]}}]}"
  |> gemini_http.extrair_texto_resposta
  |> should.equal(Ok("Olá, mundo."))
}

pub fn parte_sem_texto_nao_derruba_a_resposta_test() {
  "{\"candidates\":[{\"content\":{\"parts\":[{\"thoughtSignature\":\"abc\"},{\"text\":\"Resposta.\"}]}}]}"
  |> gemini_http.extrair_texto_resposta
  |> should.equal(Ok("Resposta."))
}

pub fn parte_de_pensamento_fica_de_fora_test() {
  "{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"rascunho\",\"thought\":true},{\"text\":\"Final.\"}]}}]}"
  |> gemini_http.extrair_texto_resposta
  |> should.equal(Ok("Final."))
}

pub fn resposta_sem_texto_e_erro_test() {
  "{\"candidates\":[{\"finishReason\":\"SAFETY\"}]}"
  |> gemini_http.extrair_texto_resposta
  |> should.be_error
}

pub fn delecao_com_status_2xx_e_sucesso_test() {
  gemini_http.interpretar_delecao(200) |> should.equal(Ok(Nil))
  gemini_http.interpretar_delecao(204) |> should.equal(Ok(Nil))
}

pub fn delecao_de_arquivo_que_ja_nao_existe_e_sucesso_test() {
  gemini_http.interpretar_delecao(404) |> should.equal(Ok(Nil))
}

pub fn delecao_recusada_e_erro_test() {
  gemini_http.interpretar_delecao(403) |> should.be_error
  gemini_http.interpretar_delecao(500) |> should.be_error
  gemini_http.interpretar_delecao(302) |> should.be_error
}

pub fn interpretar_estado_arquivo_json_test() {
  gemini_http.interpretar_estado_arquivo("{\"state\":\"ACTIVE\"}")
  |> should.equal(gemini_http.ArquivoAtivo)
  gemini_http.interpretar_estado_arquivo("{\"file\":{\"state\":\"ACTIVE\"}}")
  |> should.equal(gemini_http.ArquivoAtivo)
  gemini_http.interpretar_estado_arquivo("{\"state\":\"PROCESSING\"}")
  |> should.equal(gemini_http.ArquivoProcessando)
  gemini_http.interpretar_estado_arquivo("{\"state\":\"FAILED\"}")
  |> should.equal(gemini_http.ArquivoFalhou)
}

pub fn aguardar_loop_retorna_ok_apos_processing_virar_active_test() {
  let chamadas = process.new_subject()
  let esperas = process.new_subject()
  process.send(chamadas, 1)

  let res =
    gemini_http.aguardar_loop_com(
      fn() {
        case process.receive(chamadas, 0) {
          Ok(1) -> {
            process.send(chamadas, 2)
            Ok(#(200, "{\"state\":\"PROCESSING\"}"))
          }
          _ -> Ok(#(200, "{\"state\":\"ACTIVE\"}"))
        }
      },
      fn(ms) { process.send(esperas, ms) },
      5,
      "vídeo",
    )

  res |> should.equal(Ok(Nil))
  process.receive(esperas, 0) |> should.equal(Ok(3000))
}

pub fn aguardar_loop_aborta_imediato_em_failed_sem_abrir_disjuntor_test() {
  let esperas = process.new_subject()

  let res =
    gemini_http.aguardar_loop_com(
      fn() { Ok(#(200, "{\"state\":\"FAILED\"}")) },
      fn(ms) { process.send(esperas, ms) },
      20,
      "vídeo",
    )

  let assert Error(e) = res
  e |> should.equal(erro.ErroMidia("falha ao processar vídeo no provedor"))
  process.receive(esperas, 0) |> should.be_error
  ia_resiliente.e_falha_servico(e) |> should.be_false
}
