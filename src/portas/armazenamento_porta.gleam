// Porta para a saúde do armazenamento: o healthcheck pergunta se o banco
// responde sem conhecer o driver.

import dominio/erro.{type Erro}

pub type ArmazenamentoPorta {
  ArmazenamentoPorta(verificar: fn() -> Result(Nil, Erro))
}
