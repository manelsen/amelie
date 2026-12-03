import amelie
import gleeunit/should
import helpers/env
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
