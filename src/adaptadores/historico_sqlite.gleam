// Adaptador SQLite para histórico de conversa por chat.
// Implementa HistoricoPorta usando sqlight.

import adaptadores/sqlite_aux.{type Conexoes}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/mensagem.{type Turno, TurnoAssistente, TurnoUsuario}
import gleam/bool
import gleam/dynamic/decode
import gleam/list
import gleam/result
import gleam/string
import portas/historico_porta.{type HistoricoPorta, HistoricoPorta}
import sqlight

const schema =
  "CREATE TABLE IF NOT EXISTS historico (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  chat_id TEXT NOT NULL,
  papel TEXT NOT NULL,
  conteudo TEXT NOT NULL,
  criado_em INTEGER NOT NULL DEFAULT (unixepoch())
)"

/// Quantos turnos cada chat guarda. O que vai à IA é recortado por
/// `historico_max` (padrão 50) no core; este teto, folgado acima dele, só
/// impede a tabela de crescer sem fim e mantém a leitura de `obter` limitada.
/// `.resumo` resume o que estiver guardado.
pub const turnos_guardados_por_chat = 200

const schema_idx =
  "CREATE INDEX IF NOT EXISTS idx_historico_chat
  ON historico (chat_id, id)"

pub fn criar(conn: sqlight.Connection) -> HistoricoPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> HistoricoPorta {
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "historico", schema)
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "historico_idx", schema_idx)
  HistoricoPorta(
    obter: fn(chat_id) { obter(conns.leitura, chat_id) },
    adicionar: fn(chat_id, turnos) { adicionar(conns.escrita, chat_id, turnos) },
    limpar: fn(chat_id) { limpar(conns.escrita, chat_id) },
  )
}

fn obter(
  conn: sqlight.Connection,
  chat_id: IdChat,
) -> Result(List(Turno), Erro) {
  let sql =
    "SELECT papel, conteudo FROM historico
     WHERE chat_id = ?
     ORDER BY id ASC"

  sqlite_aux.consultar(
    conn,
    sql,
    [sqlight.text(id_chat.para_texto(chat_id))],
    turno_decoder(),
  )
}

fn turno_decoder() -> decode.Decoder(Turno) {
  use papel <- decode.then(decode.at([0], decode.string))
  use conteudo <- decode.then(decode.at([1], decode.string))
  case papel {
    "usuario" -> decode.success(TurnoUsuario(conteudo))
    _ -> decode.success(TurnoAssistente(conteudo))
  }
}

/// Um INSERT de várias linhas é atômico e dá ids consecutivos aos turnos,
/// mesmo com outros processos usando a mesma conexão.
fn adicionar(
  conn: sqlight.Connection,
  chat_id: IdChat,
  turnos: List(Turno),
) -> Result(Nil, Erro) {
  use <- bool.guard(when: list.is_empty(turnos), return: Ok(Nil))
  let chat = sqlight.text(id_chat.para_texto(chat_id))
  let linhas = list.map(turnos, fn(_) { "(?, ?, ?)" }) |> string.join(", ")
  let valores =
    list.flat_map(turnos, fn(turno) {
      let #(papel, conteudo) = case turno {
        TurnoUsuario(c) -> #("usuario", c)
        TurnoAssistente(c) -> #("assistente", c)
      }
      [chat, sqlight.text(papel), sqlight.text(conteudo)]
    })
  use _ <- result.try(sqlite_aux.executar(
    conn,
    "INSERT INTO historico (chat_id, papel, conteudo) VALUES " <> linhas,
    valores,
  ))
  podar(conn, chat)
}

/// Apaga os turnos do chat além dos `turnos_guardados_por_chat` mais novos.
fn podar(conn: sqlight.Connection, chat: sqlight.Value) -> Result(Nil, Erro) {
  let sql =
    "DELETE FROM historico
     WHERE chat_id = ?1
       AND id <= (SELECT id FROM historico WHERE chat_id = ?1
                  ORDER BY id DESC LIMIT 1 OFFSET ?2)"
  sqlite_aux.executar(conn, sql, [chat, sqlight.int(turnos_guardados_por_chat)])
}

fn limpar(conn: sqlight.Connection, chat_id: IdChat) -> Result(Nil, Erro) {
  sqlite_aux.executar(conn, "DELETE FROM historico WHERE chat_id = ?", [
    sqlight.text(id_chat.para_texto(chat_id)),
  ])
}
