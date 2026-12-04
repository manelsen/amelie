//// Máquina de decisão pura para falhas de entrega de mensagens.
//// Compartilhada entre o envio imediato (`entrega_auditada`) e a fila offline.

import dominio/erro.{type Erro}

pub type AcaoFalhaEntrega {
  AguardarSessao(erro_registrado: String, novas_tentativas: Int)
  DescartarDefinitivo(erro_registrado: String, novas_tentativas: Int)
  RetentarDepois(erro_registrado: String, novas_tentativas: Int)
}

pub fn classificar(erro: Erro, tentativas_atuais: Int) -> AcaoFalhaEntrega {
  case erro.e_sessao_indisponivel(erro), erro.e_entrega_definitiva(erro) {
    True, _ -> AguardarSessao(erro.descricao(erro), tentativas_atuais)
    _, True ->
      DescartarDefinitivo(
        erro.descricao(erro) <> " (descarte definitivo)",
        tentativas_atuais + 1,
      )
    _, False -> RetentarDepois(erro.descricao(erro), tentativas_atuais + 1)
  }
}
