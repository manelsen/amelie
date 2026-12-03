import core/decisao_entrega.{AguardarSessao, DescartarDefinitivo, RetentarDepois}
import dominio/erro
import gleeunit/should

pub fn classifica_falha_de_entrega_por_tipo_do_erro_test() {
  decisao_entrega.classificar(erro.sessao_whatsapp("ws caiu"), 2)
  |> should.equal(AguardarSessao("Comunicação: ws caiu", 2))

  decisao_entrega.classificar(erro.entrega_recusada("403 blocked"), 1)
  |> should.equal(DescartarDefinitivo(
    "Comunicação: 403 blocked (descarte definitivo)",
    2,
  ))

  decisao_entrega.classificar(erro.comunicacao("502"), 0)
  |> should.equal(RetentarDepois("Comunicação: 502", 1))
}
