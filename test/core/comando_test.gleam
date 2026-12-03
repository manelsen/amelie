import core/comando/despachante
import core/processador
import dominio/acao.{
  AlterarModelo, EnviarResposta, ResetarWhatsApp, SalvarConfig,
  SolicitarPareamento,
}
import dominio/config.{Config}
import dominio/provedor
import gleam/string
import gleeunit/should
import helpers/fixtures

fn cfg(legenda: Bool) {
  Config(..fixtures.config_padrao(), legenda_ativo: legenda)
}

pub fn legenda_on_liga_test() {
  let assert Ok([SalvarConfig(nova), EnviarResposta(_, texto)]) =
    despachante.executar("legenda", "on", cfg(False))
  nova.legenda_ativo |> should.be_true
  texto |> should.equal("Legenda ativada.")
}

pub fn legenda_off_com_legenda_desligada_continua_desligada_test() {
  let assert Ok([SalvarConfig(nova), EnviarResposta(_, texto)]) =
    despachante.executar("legenda", "off", cfg(False))
  nova.legenda_ativo |> should.be_false
  texto |> should.equal("Legenda desativada.")
}

pub fn legenda_sem_argumento_alterna_test() {
  let assert Ok([SalvarConfig(a), EnviarResposta(_, ta)]) =
    despachante.executar("legenda", "", cfg(False))
  a.legenda_ativo |> should.be_true
  ta |> should.equal("Legenda ativada.")
  let assert Ok([SalvarConfig(b), EnviarResposta(_, tb)]) =
    despachante.executar("legenda", "", cfg(True))
  b.legenda_ativo |> should.be_false
  tb |> should.equal("Legenda desativada.")
}

pub fn comando_com_acento_ja_parseado_test() {
  let assert Ok([SalvarConfig(a), EnviarResposta(_, _)]) =
    despachante.executar("áudio", "off", fixtures.config_padrao())
  a.audio_ativo |> should.be_false
}

pub fn processar_comando_video_acentuado_test() {
  let msg = fixtures.mensagem_comando("vídeo", "off")
  let assert Ok([SalvarConfig(a), EnviarResposta(_, _)]) =
    processador.processar(
      msg,
      fixtures.config_padrao(),
      [],
      processador.UsuarioComum,
    )
  a.video_ativo |> should.be_false
}

pub fn processar_texto_legenda_on_sem_ponto_test() {
  let msg = fixtures.mensagem_texto("legenda on")
  let assert Ok([SalvarConfig(nova), EnviarResposta(_, texto)]) =
    processador.processar(msg, cfg(False), [], processador.UsuarioComum)
  nova.legenda_ativo |> should.be_true
  texto |> should.equal("Legenda ativada.")
}

pub fn aliases_pair_whatsapp_e_reset_whatsapp_no_despachante_test() {
  let msg_pair = fixtures.mensagem_texto("pair 5531999990000")
  let assert Ok([SolicitarPareamento(_, "5531999990000")]) =
    processador.processar(
      msg_pair,
      fixtures.config_padrao(),
      [],
      processador.UsuarioComum,
    )

  let msg_wa = fixtures.mensagem_texto(".whatsapp")
  let assert Ok([SolicitarPareamento(_, "")]) =
    processador.processar(
      msg_wa,
      fixtures.config_padrao(),
      [],
      processador.UsuarioComum,
    )

  let msg_reset = fixtures.mensagem_texto("reset-whatsapp")
  let assert Ok([ResetarWhatsApp(_, "")]) =
    processador.processar(
      msg_reset,
      fixtures.config_padrao(),
      [],
      processador.UsuarioComum,
    )
}

pub fn modelo_valida_provedor_tipado_test() {
  let assert Ok([AlterarModelo(_, provedor.Gemini, "gemini-2.5-pro")]) =
    despachante.executar(
      "modelo",
      "gemini/gemini-2.5-pro",
      fixtures.config_padrao(),
    )

  let assert Ok([AlterarModelo(_, provedor.OpenRouter, "openai/gpt-4o")]) =
    despachante.executar(
      "modelo",
      " OpenRouter / openai/gpt-4o ",
      fixtures.config_padrao(),
    )

  let assert Ok([EnviarResposta(_, erro_txt)]) =
    despachante.executar("modelo", "desconhecido/foo", fixtures.config_padrao())
  string.contains(erro_txt, "Provedor desconhecido") |> should.be_true
}
