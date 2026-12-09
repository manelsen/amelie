import amelie
import gleeunit/should
import helpers/env
import logging
import shell/sistema

pub fn garantir_aplicacoes_iniciadas_retorna_nil_exato_test() {
  let retorno = amelie.garantir_aplicacoes_iniciadas()
  retorno |> should.equal(Nil)
}

pub fn ler_env_preserva_acentos_e_emoji_utf8_test() {
  let valor = "Amélie — café 🚀"
  env.com_variavel("AMELIE_TEST_UTF8_ENV", valor, fn() {
    sistema.ler_env("AMELIE_TEST_UTF8_ENV")
    |> should.equal(Ok(valor))
  })
}

pub fn parsear_nivel_log_reconhece_niveis_e_fallback_info_test() {
  sistema.parsear_nivel_log("debug") |> should.equal(logging.Debug)
  sistema.parsear_nivel_log(" DEBUG ") |> should.equal(logging.Debug)
  sistema.parsear_nivel_log("info") |> should.equal(logging.Info)
  sistema.parsear_nivel_log("warn") |> should.equal(logging.Warning)
  sistema.parsear_nivel_log("WARNING") |> should.equal(logging.Warning)
  sistema.parsear_nivel_log("error") |> should.equal(logging.Error)
  sistema.parsear_nivel_log("") |> should.equal(logging.Info)
  sistema.parsear_nivel_log("desconhecido") |> should.equal(logging.Info)
}
