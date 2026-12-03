// Adaptador SQLite para rastreamento de usuários.

import adaptadores/sqlite_aux.{type Conexoes}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import gleam/option
import gleam/result
import portas/usuario_porta.{type UsuarioPorta, UsuarioPorta}
import sqlight

const schema =
  "CREATE TABLE IF NOT EXISTS usuarios (
  chat_id TEXT PRIMARY KEY,
  last_seen INTEGER NOT NULL
)"

pub fn criar(conn: sqlight.Connection) -> UsuarioPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> UsuarioPorta {
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "usuario", schema)
  UsuarioPorta(
    registrar: fn(chat_id) { registrar(conns.escrita, chat_id) },
    contar: fn() { contar(conns.leitura) },
    listar: fn() { listar(conns.leitura) },
  )
}

fn registrar(conn: sqlight.Connection, chat_id: IdChat) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "INSERT INTO usuarios (chat_id, last_seen) VALUES (?, unixepoch())
     ON CONFLICT(chat_id) DO UPDATE SET last_seen = excluded.last_seen",
    [sqlight.text(id_chat.para_texto(chat_id))],
  )
}

fn contar(conn: sqlight.Connection) -> Result(Int, Erro) {
  sqlite_aux.contar_linhas(conn, "SELECT COUNT(*) FROM usuarios", [])
}

/// Linhas com ID ilegível são puladas, para não esconder a lista inteira.
fn listar(conn: sqlight.Connection) -> Result(List(IdChat), Erro) {
  sqlite_aux.consultar(
    conn,
    "SELECT chat_id FROM usuarios ORDER BY last_seen DESC",
    [],
    sqlite_aux.id_chat_opcional_decoder(0),
  )
  |> result.map(option.values)
}
