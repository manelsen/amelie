import adaptadores/sqlite_aux.{type Conexoes}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import gleam/dynamic/decode
import portas/grupo_porta.{type GrupoPorta, GrupoPorta}
import sqlight

const schema =
  "CREATE TABLE IF NOT EXISTS grupos (
  chat_id TEXT PRIMARY KEY,
  nome TEXT NOT NULL,
  last_seen INTEGER NOT NULL
)"

pub fn criar(conn: sqlight.Connection) -> GrupoPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> GrupoPorta {
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "grupo", schema)
  GrupoPorta(
    registrar: fn(chat_id, nome) { registrar(conns.escrita, chat_id, nome) },
    listar: fn() { listar(conns.leitura) },
  )
}

fn registrar(
  conn: sqlight.Connection,
  chat_id: IdChat,
  nome: String,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "INSERT INTO grupos (chat_id, nome, last_seen) VALUES (?, ?, unixepoch())
     ON CONFLICT(chat_id) DO UPDATE SET last_seen = excluded.last_seen, nome = excluded.nome",
    [sqlight.text(id_chat.para_texto(chat_id)), sqlight.text(nome)],
  )
}

fn listar(conn: sqlight.Connection) -> Result(List(String), Erro) {
  sqlite_aux.consultar(
    conn,
    "SELECT chat_id || ' (' || nome || ')' FROM grupos ORDER BY last_seen DESC",
    [],
    decode.at([0], decode.string),
  )
}
