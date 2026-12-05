// Testes de quais erros de IA contam para o disjuntor.

import dominio/erro
import gleam/erlang/process
import gleeunit/should
import helpers/portas_fake
import portas/ia_porta
import shell/cache_ia
import shell/disjuntor.{Config, Fechado}
import shell/ia_resiliente

fn porta_com_erro(e: erro.Erro) {
  let assert Ok(cb) =
    disjuntor.iniciar_com_config(Config(
      limite_falhas: 2,
      reset_ms: 60_000,
      timeout_sondagem_ms: 1000,
    ))
  let assert Ok(cache) = cache_ia.iniciar()
  #(ia_resiliente.envolver(portas_fake.ia_erro(e), cb, cache), cb)
}

pub fn erro_da_requisicao_nao_abre_o_circuito_test() {
  let #(ia, cb) = porta_com_erro(erro.ia_status("Gemini", 400))

  ia.processar_imagem(<<>>, "image/png", "p", "m") |> should.be_error
  ia.processar_imagem(<<>>, "image/png", "p", "m") |> should.be_error
  ia.processar_imagem(<<>>, "image/png", "p", "m") |> should.be_error

  disjuntor.obter_estado(cb) |> should.equal(Fechado(0))
  disjuntor.pode_executar(cb) |> should.be_true
}

pub fn erro_5xx_conta_para_o_disjuntor_test() {
  let #(ia, cb) = porta_com_erro(erro.ia_status("Gemini", 500))

  ia.processar_imagem(<<>>, "image/png", "p", "m") |> should.be_error

  disjuntor.obter_estado(cb) |> should.equal(Fechado(1))
}

pub fn classifica_falhas_do_servico_test() {
  ia_resiliente.e_falha_servico(erro.ia_status("Gemini", 429))
  |> should.be_true
  ia_resiliente.e_falha_servico(erro.ia_status("OpenRouter", 503))
  |> should.be_true
  ia_resiliente.e_falha_servico(erro.ErroTimeout("gerar_texto"))
  |> should.be_true
  ia_resiliente.e_falha_servico(erro.ia_invalida(
    "formato de resposta Gemini inesperado",
  ))
  |> should.be_false
  ia_resiliente.e_falha_servico(erro.ia_status("Gemini", 400))
  |> should.be_false
}

pub fn classifica_falhas_de_upload_test() {
  ia_resiliente.e_falha_servico(erro.upload_servico(
    "upload status 503: indisponível",
  ))
  |> should.be_true
  ia_resiliente.e_falha_servico(erro.upload_servico("upload status 429: quota"))
  |> should.be_true
  ia_resiliente.e_falha_servico(erro.upload_servico("{failed_connect,[]}"))
  |> should.be_true
  ia_resiliente.e_falha_servico(erro.upload_servico("timeout"))
  |> should.be_true
  ia_resiliente.e_falha_servico(erro.upload_servico(
    "timeout aguardando vídeo ficar ativo",
  ))
  |> should.be_true
  ia_resiliente.e_falha_servico(erro.upload_invalido(
    "upload status 400: inválido",
  ))
  |> should.be_false
  ia_resiliente.e_falha_servico(erro.upload_invalido(
    "OpenRouter não suporta upload direto de vídeo",
  ))
  |> should.be_false
  ia_resiliente.e_falha_servico(erro.upload_invalido(
    "status inesperado ao ativar vídeo: 403",
  ))
  |> should.be_false
}

pub fn recusa_de_conteudo_nao_e_retentada_test() {
  // Uma recusa encerra o pedido: nada de nova tentativa nem circuito aberto.
  let chamadas = process.new_subject()
  let recusa = erro.conteudo_recusado("finishReason=SAFETY")
  let porta =
    ia_porta.IAPorta(
      ..portas_fake.ia_erro(recusa),
      processar_imagem: fn(_, _, _, _) {
        process.send(chamadas, Nil)
        Error(recusa)
      },
    )
  let assert Ok(cb) = disjuntor.iniciar()
  let assert Ok(cache) = cache_ia.iniciar()
  let ia = ia_resiliente.envolver_com_espera(porta, cb, cache, 1)

  ia.processar_imagem(<<>>, "image/png", "p", "m")
  |> should.equal(Error(recusa))

  process.receive(chamadas, 100) |> should.equal(Ok(Nil))
  process.receive(chamadas, 100) |> should.equal(Error(Nil))
  disjuntor.obter_estado(cb) |> should.equal(Fechado(0))
}
