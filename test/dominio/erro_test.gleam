import dominio/erro
import gleam/list
import gleeunit/should

pub fn ia_permite_retentativa_matriz_test() {
  [
    erro.comunicacao("timeout rede"),
    erro.ia_transitoria("ocupado"),
    erro.ia_status("Gemini", 429),
    erro.ia_status("OpenRouter", 503),
  ]
  |> list.each(fn(e) { erro.ia_permite_retentativa(e) |> should.be_true })

  [
    erro.sessao_whatsapp("desconectado"),
    erro.entrega_recusada("403"),
    erro.ia_servico("500"),
    erro.ia_invalida("400"),
    erro.ia_status("Gemini", 400),
    erro.ia_status("Gemini", 500),
    erro.ErroTimeout("http"),
    erro.upload_servico("upload 503"),
    erro.upload_invalido("upload 400"),
    erro.ErroMidia("vazia"),
    erro.ErroBancoDados("locked"),
    erro.ErroValidacao("campo", "motivo"),
    erro.ErroComandoDesconhecido("x"),
    erro.ErroNaoAutorizado,
  ]
  |> list.each(fn(e) { erro.ia_permite_retentativa(e) |> should.be_false })
}

pub fn conta_para_disjuntor_matriz_test() {
  [
    erro.comunicacao("rede"),
    erro.sessao_whatsapp("ws"),
    erro.entrega_recusada("403"),
    erro.ErroTimeout("ia"),
    erro.ia_transitoria("429"),
    erro.ia_servico("500"),
    erro.ia_status("Gemini", 429),
    erro.ia_status("Gemini", 500),
    erro.ia_status("OpenRouter", 503),
    erro.upload_servico("upload 503"),
  ]
  |> list.each(fn(e) { erro.conta_para_disjuntor(e) |> should.be_true })

  [
    erro.ia_invalida("json inesperado"),
    erro.ia_status("Gemini", 400),
    erro.ia_status("Gemini", 403),
    erro.upload_invalido("upload 400"),
    erro.ErroMidia("vazia"),
    erro.ErroBancoDados("io"),
    erro.ErroValidacao("a", "b"),
    erro.ErroComandoDesconhecido("cmd"),
    erro.ErroNaoAutorizado,
  ]
  |> list.each(fn(e) { erro.conta_para_disjuntor(e) |> should.be_false })
}

pub fn sessao_e_entrega_definitiva_matriz_test() {
  erro.e_sessao_indisponivel(erro.sessao_whatsapp("ws")) |> should.be_true
  erro.e_sessao_indisponivel(erro.comunicacao("502")) |> should.be_false
  erro.e_sessao_indisponivel(erro.entrega_recusada("403")) |> should.be_false
  erro.e_sessao_indisponivel(erro.ErroTimeout("ws")) |> should.be_false

  [
    erro.ErroValidacao("c", "m"),
    erro.ErroNaoAutorizado,
    erro.ErroComandoDesconhecido("x"),
    erro.entrega_recusada("bot blocked"),
  ]
  |> list.each(fn(e) { erro.e_entrega_definitiva(e) |> should.be_true })

  [
    erro.comunicacao("502"),
    erro.sessao_whatsapp("ws"),
    erro.ErroTimeout("http"),
    erro.ErroBancoDados("locked"),
    erro.ia_transitoria("429"),
  ]
  |> list.each(fn(e) { erro.e_entrega_definitiva(e) |> should.be_false })
}

pub fn ia_status_e_descricao_test() {
  erro.ia_status("Gemini", 429)
  |> should.equal(erro.ia_transitoria("rate limit Gemini"))
  erro.ia_status("OpenRouter", 503)
  |> should.equal(erro.ia_transitoria("OpenRouter retornou status 503"))
  erro.ia_status("Gemini", 502)
  |> should.equal(erro.ia_servico("Gemini retornou status 502"))
  erro.ia_status("Gemini", 400)
  |> should.equal(erro.ia_invalida("Gemini retornou status 400"))

  erro.descricao(erro.comunicacao("a")) |> should.equal("Comunicação: a")
  erro.descricao(erro.ErroTimeout("op")) |> should.equal("Timeout em: op")
  erro.descricao(erro.ia_invalida("b")) |> should.equal("IA: b")
  erro.descricao(erro.ErroBancoDados("c")) |> should.equal("Banco: c")
  erro.descricao(erro.ErroValidacao("c", "m"))
  |> should.equal("Validação [c]: m")
  erro.descricao(erro.ErroComandoDesconhecido("x"))
  |> should.equal("Comando desconhecido: .x")
  erro.descricao(erro.ErroNaoAutorizado) |> should.equal("Não autorizado")
  erro.descricao(erro.ErroMidia("m")) |> should.equal("Mídia: m")
  erro.descricao(erro.upload_servico("u")) |> should.equal("Upload: u")
}

pub fn conteudo_recusado_nao_e_retentado_nem_conta_para_disjuntor_test() {
  let e = erro.conteudo_recusado("finishReason=SAFETY")
  erro.ia_permite_retentativa(e) |> should.be_false
  erro.conta_para_disjuntor(e) |> should.be_false
  erro.e_conteudo_recusado(e) |> should.be_true
  erro.e_conteudo_recusado(erro.ia_invalida("x")) |> should.be_false
  erro.descricao(e) |> should.equal("Conteúdo recusado: finishReason=SAFETY")
}
