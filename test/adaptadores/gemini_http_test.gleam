import adaptadores/gemini_http
import dominio/erro
import dominio/mensagem
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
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
  "{\"candidates\":[{\"finishReason\":\"MAX_TOKENS\"}]}"
  |> gemini_http.extrair_texto_resposta
  |> should.equal(
    Error(erro.ia_invalida("formato de resposta Gemini inesperado")),
  )
}

pub fn bloqueio_por_seguranca_e_recusa_test() {
  "{\"candidates\":[{\"finishReason\":\"SAFETY\"}]}"
  |> gemini_http.extrair_texto_resposta
  |> should.equal(Error(erro.conteudo_recusado("finishReason=SAFETY")))
}

pub fn bloqueio_com_texto_parcial_continua_recusa_test() {
  // Texto que chegou antes do corte não vai ao usuário.
  "{\"candidates\":[{\"finishReason\":\"PROHIBITED_CONTENT\",\"content\":{\"parts\":[{\"text\":\"A imagem mostra\"}]}}]}"
  |> gemini_http.extrair_texto_resposta
  |> should.equal(
    Error(erro.conteudo_recusado("finishReason=PROHIBITED_CONTENT")),
  )
}

pub fn prompt_bloqueado_e_recusa_test() {
  "{\"promptFeedback\":{\"blockReason\":\"SAFETY\"}}"
  |> gemini_http.extrair_texto_resposta
  |> should.equal(Error(erro.conteudo_recusado("blockReason=SAFETY")))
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

// ---------------------------------------------------------------------------
// Configurações de segurança: toda requisição ao Gemini leva o filtro, nas
// quatro categorias. Mídia visual (imagem, figurinha, documento, vídeo)
// bloqueia de probabilidade média para cima; conversa e áudio, só a alta.
// O limite baixo em tudo recusou 37 de ~100 mídias em 06/12, inclusive
// áudio e texto comuns.
// ---------------------------------------------------------------------------

fn configuracoes_de_seguranca(corpo: String) -> List(#(String, String)) {
  let item = {
    use categoria <- decode.field("category", decode.string)
    use limite <- decode.field("threshold", decode.string)
    decode.success(#(categoria, limite))
  }
  let assert Ok(lista) =
    json.parse(corpo, decode.at(["safetySettings"], decode.list(item)))
  lista
}

fn seguranca_esperada(limite: String) -> List(#(String, String)) {
  [
    #("HARM_CATEGORY_SEXUALLY_EXPLICIT", limite),
    #("HARM_CATEGORY_HARASSMENT", limite),
    #("HARM_CATEGORY_HATE_SPEECH", limite),
    #("HARM_CATEGORY_DANGEROUS_CONTENT", limite),
  ]
}

pub fn midia_visual_bloqueia_de_media_para_cima_test() {
  let corpos = [
    gemini_http.corpo_inline(<<1, 2, 3>>, "image/jpeg", "prompt"),
    gemini_http.corpo_inline(<<1, 2, 3>>, "image/webp", "prompt"),
    gemini_http.corpo_inline(<<1, 2, 3>>, "application/pdf", "prompt"),
    gemini_http.corpo_video("https://exemplo/arquivo", "prompt"),
  ]
  list.each(corpos, fn(corpo) {
    gemini_http.corpo_para_texto(corpo)
    |> configuracoes_de_seguranca
    |> should.equal(seguranca_esperada("BLOCK_MEDIUM_AND_ABOVE"))
  })
}

pub fn conversa_e_audio_bloqueiam_so_o_alto_test() {
  let corpos = [
    gemini_http.corpo_texto([mensagem.TurnoUsuario("oi")], "prompt"),
    gemini_http.corpo_arquivo_com_system(
      "https://exemplo/arquivo",
      "audio/ogg",
      "prompt",
    ),
  ]
  list.each(corpos, fn(corpo) {
    gemini_http.corpo_para_texto(corpo)
    |> configuracoes_de_seguranca
    |> should.equal(seguranca_esperada("BLOCK_ONLY_HIGH"))
  })
}
