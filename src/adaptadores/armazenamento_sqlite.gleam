//// Saúde do SQLite: uma consulta trivial confirma que a conexão responde.

import adaptadores/sqlite_aux.{type Conexoes}
import gleam/result
import portas/armazenamento_porta.{type ArmazenamentoPorta, ArmazenamentoPorta}
import sqlight

pub fn criar(conn: sqlight.Connection) -> ArmazenamentoPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> ArmazenamentoPorta {
  ArmazenamentoPorta(verificar: fn() {
    use _ <- result.try(
      sqlight.exec("SELECT 1;", conns.escrita)
      |> result.map_error(fn(err) { err.message }),
    )
    case conns.compartilhada {
      True -> Ok(Nil)
      False ->
        sqlight.exec("SELECT 1;", conns.leitura)
        |> result.map_error(fn(err) { err.message })
    }
  })
}
