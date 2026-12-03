//// Helpers compartilhados entre adaptadores SQLite: abertura de par
//// leitura/escrita em WAL, validação de DDL, execução de queries e
//// mapeamento uniforme de erros para `dominio/erro.ErroBancoDados`.

import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import gleam/dynamic/decode
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import logging
import sqlight

/// Par de conexões SQLite. Em banco em memória, leitura e escrita apontam para
/// a mesma conexão (`compartilhada: True`), pois bancos `:memory:` privados são
/// isolados por conexão. Em arquivo, `escrita` usa WAL e `leitura` usa
/// `query_only = ON`, aproveitando leituras concorrentes sem bloquear no mutex
/// da conexão de escrita.
pub type Conexoes {
  Conexoes(
    leitura: sqlight.Connection,
    escrita: sqlight.Connection,
    compartilhada: Bool,
  )
}

/// Embrulha uma conexão já aberta (ex.: bancos `:memory:` em testes).
pub fn uma(conn: sqlight.Connection) -> Conexoes {
  Conexoes(leitura: conn, escrita: conn, compartilhada: True)
}

/// Abre conexões SQLite configuradas com pragmas validados.
pub fn abrir_par(caminho: String) -> Result(Conexoes, Erro) {
  case caminho == ":memory:" || string.contains(caminho, "mode=memory") {
    True -> {
      use conn <- result.try(
        sqlight.open(caminho) |> result.map_error(erro_sqlite),
      )
      case
        sqlight.exec(
          "PRAGMA busy_timeout = 5000; PRAGMA foreign_keys = ON;",
          conn,
        )
      {
        Ok(Nil) -> Ok(uma(conn))
        Error(e) -> {
          let _ = sqlight.close(conn)
          Error(erro_sqlite(e))
        }
      }
    }
    False -> {
      use escrita <- result.try(
        sqlight.open(caminho) |> result.map_error(erro_sqlite),
      )
      let pragmas_escrita =
        "PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 5000; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON;"
      case sqlight.exec(pragmas_escrita, escrita) {
        Error(e) -> {
          let _ = sqlight.close(escrita)
          Error(erro_sqlite(e))
        }
        Ok(Nil) ->
          case sqlight.open(caminho) {
            Error(e) -> {
              let _ = sqlight.close(escrita)
              Error(erro_sqlite(e))
            }
            Ok(leitura) ->
              case
                sqlight.exec(
                  "PRAGMA busy_timeout = 5000; PRAGMA query_only = ON;",
                  leitura,
                )
              {
                Ok(Nil) ->
                  Ok(Conexoes(
                    leitura: leitura,
                    escrita: escrita,
                    compartilhada: False,
                  ))
                Error(e) -> {
                  let _ = sqlight.close(leitura)
                  let _ = sqlight.close(escrita)
                  Error(erro_sqlite(e))
                }
              }
          }
      }
    }
  }
}

/// Fecha as conexões do par sem fechar duas vezes quando compartilhada.
pub fn fechar_par(conns: Conexoes) -> Nil {
  let _ = sqlight.close(conns.escrita)
  case conns.compartilhada {
    True -> Nil
    False -> {
      let _ = sqlight.close(conns.leitura)
      Nil
    }
  }
}

/// Abre o par de conexões, executa `f` e fecha ao final.
pub fn com_conexoes(caminho: String, f: fn(Conexoes) -> a) -> Result(a, Erro) {
  use conns <- result.try(abrir_par(caminho))
  let valor = f(conns)
  fechar_par(conns)
  Ok(valor)
}

pub fn erro_sqlite(e: sqlight.Error) -> Erro {
  erro.ErroBancoDados(e.message)
}

/// Aplica DDL na inicialização registrando falha explícita se o schema falhar.
pub fn aplicar_ddl(
  conn: sqlight.Connection,
  modulo: String,
  sql: String,
) -> Result(Nil, Erro) {
  case sqlight.exec(sql, conn) {
    Ok(Nil) -> Ok(Nil)
    Error(e) -> {
      logging.log(
        logging.Error,
        "SQLite DDL falhou em " <> modulo <> ": " <> e.message,
      )
      Error(erro_sqlite(e))
    }
  }
}

pub fn executar(
  conn: sqlight.Connection,
  sql: String,
  params: List(sqlight.Value),
) -> Result(Nil, Erro) {
  sqlight.query(sql, on: conn, with: params, expecting: decode.dynamic)
  |> result.replace(Nil)
  |> result.map_error(erro_sqlite)
}

pub fn consultar(
  conn: sqlight.Connection,
  sql: String,
  params: List(sqlight.Value),
  decoder: decode.Decoder(a),
) -> Result(List(a), Erro) {
  sqlight.query(sql, on: conn, with: params, expecting: decoder)
  |> result.map_error(erro_sqlite)
}

pub fn consultar_primeiro(
  conn: sqlight.Connection,
  sql: String,
  params: List(sqlight.Value),
  decoder: decode.Decoder(a),
) -> Result(Option(a), Erro) {
  use linhas <- result.try(consultar(conn, sql, params, decoder))
  case linhas {
    [primeiro, ..] -> Ok(Some(primeiro))
    [] -> Ok(None)
  }
}

/// Consulta `COUNT(*)` propagando erros de banco em vez de mascará-los como `0`.
pub fn contar_linhas(
  conn: sqlight.Connection,
  sql: String,
  params: List(sqlight.Value),
) -> Result(Int, Erro) {
  consultar_primeiro(conn, sql, params, decode.at([0], decode.int))
  |> result.map(option.unwrap(_, 0))
}

/// Decodifica coluna `IdChat` como `None` se ilegível, evitando que uma linha
/// corrompida derrube uma listagem inteira.
pub fn id_chat_opcional_decoder(indice: Int) -> decode.Decoder(Option(IdChat)) {
  decode.at([indice], decode.string)
  |> decode.map(fn(s) { id_chat.de_texto(s) |> option.from_result })
}
