// Adaptador SQLite para histórico de conversa por chat.
// Implementa HistoricoPorta usando sqlight.

import adaptadores/sqlite_aux.{type Conexoes}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/mensagem.{
  type BlocoResumo, type Turno, BlocoResumo, TurnoAssistente, TurnoUsuario,
}
import gleam/bool
import gleam/dynamic/decode
import gleam/list
import gleam/regexp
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

const schema_blocos =
  "CREATE TABLE IF NOT EXISTS resumos_bloco (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  chat_id TEXT NOT NULL,
  indice_bloco INTEGER NOT NULL,
  turno_inicio_id INTEGER NOT NULL,
  turno_fim_id INTEGER NOT NULL,
  resumo TEXT NOT NULL,
  criado_em INTEGER NOT NULL DEFAULT (unixepoch()),
  UNIQUE(chat_id, indice_bloco)
)"

const schema_blocos_idx =
  "CREATE INDEX IF NOT EXISTS idx_resumos_bloco_chat
  ON resumos_bloco (chat_id, indice_bloco)"

const schema_blocos_fts =
  "CREATE VIRTUAL TABLE IF NOT EXISTS resumos_bloco_fts USING fts5(
  resumo,
  chat_id UNINDEXED,
  content='resumos_bloco',
  content_rowid='id',
  tokenize='unicode61 remove_diacritics 2'
)"

const schema_blocos_fts_ai =
  "CREATE TRIGGER IF NOT EXISTS resumos_bloco_ai AFTER INSERT ON resumos_bloco BEGIN
  INSERT INTO resumos_bloco_fts(rowid, resumo, chat_id)
  VALUES (new.id, new.resumo, new.chat_id);
END"

const schema_blocos_fts_ad =
  "CREATE TRIGGER IF NOT EXISTS resumos_bloco_ad AFTER DELETE ON resumos_bloco BEGIN
  INSERT INTO resumos_bloco_fts(resumos_bloco_fts, rowid, resumo, chat_id)
  VALUES ('delete', old.id, old.resumo, old.chat_id);
END"

pub fn criar(conn: sqlight.Connection) -> HistoricoPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> HistoricoPorta {
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "historico", schema)
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "historico_idx", schema_idx)
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "resumos_bloco", schema_blocos)
  let _ =
    sqlite_aux.aplicar_ddl(
      conns.escrita,
      "resumos_bloco_idx",
      schema_blocos_idx,
    )
  let _ =
    sqlite_aux.aplicar_ddl(
      conns.escrita,
      "resumos_bloco_fts",
      schema_blocos_fts,
    )
  let _ =
    sqlite_aux.aplicar_ddl(
      conns.escrita,
      "resumos_bloco_ai",
      schema_blocos_fts_ai,
    )
  let _ =
    sqlite_aux.aplicar_ddl(
      conns.escrita,
      "resumos_bloco_ad",
      schema_blocos_fts_ad,
    )
  HistoricoPorta(
    obter: fn(chat_id) { obter(conns.leitura, chat_id) },
    adicionar: fn(chat_id, turnos) { adicionar(conns.escrita, chat_id, turnos) },
    limpar: fn(chat_id) { limpar(conns.escrita, chat_id) },
    obter_blocos: fn(chat_id) { obter_blocos(conns.leitura, chat_id) },
    salvar_bloco: fn(chat_id, inicio_id, fim_id, resumo) {
      salvar_bloco(conns.escrita, chat_id, inicio_id, fim_id, resumo)
    },
    buscar_blocos: fn(chat_id, consulta, limite) {
      buscar_blocos(conns.leitura, chat_id, consulta, limite)
    },
    obter_turnos_abertos: fn(chat_id) {
      obter_turnos_abertos(conns.leitura, chat_id)
    },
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
  let chat = sqlight.text(id_chat.para_texto(chat_id))
  use _ <- result.try(
    sqlite_aux.executar(conn, "DELETE FROM historico WHERE chat_id = ?", [chat]),
  )
  sqlite_aux.executar(conn, "DELETE FROM resumos_bloco WHERE chat_id = ?", [
    chat,
  ])
}

fn bloco_decoder() -> decode.Decoder(BlocoResumo) {
  use id <- decode.then(decode.at([0], decode.int))
  use indice_bloco <- decode.then(decode.at([1], decode.int))
  use turno_inicio_id <- decode.then(decode.at([2], decode.int))
  use turno_fim_id <- decode.then(decode.at([3], decode.int))
  use resumo <- decode.then(decode.at([4], decode.string))
  use criado_em <- decode.then(decode.at([5], decode.int))
  decode.success(BlocoResumo(
    id:,
    indice_bloco:,
    turno_inicio_id:,
    turno_fim_id:,
    resumo:,
    criado_em:,
  ))
}

fn obter_blocos(
  conn: sqlight.Connection,
  chat_id: IdChat,
) -> Result(List(BlocoResumo), Erro) {
  let sql =
    "SELECT id, indice_bloco, turno_inicio_id, turno_fim_id, resumo, criado_em
     FROM resumos_bloco
     WHERE chat_id = ?
     ORDER BY indice_bloco ASC"
  sqlite_aux.consultar(
    conn,
    sql,
    [sqlight.text(id_chat.para_texto(chat_id))],
    bloco_decoder(),
  )
}

/// Sela um bloco imutável somente se `turno_fim_id` avançar além do último
/// bloco já selado para o chat (idempotente sob selagens concorrentes).
fn salvar_bloco(
  conn: sqlight.Connection,
  chat_id: IdChat,
  turno_inicio_id: Int,
  turno_fim_id: Int,
  resumo: String,
) -> Result(Nil, Erro) {
  let chat = sqlight.text(id_chat.para_texto(chat_id))
  let sql =
    "INSERT INTO resumos_bloco (chat_id, indice_bloco, turno_inicio_id, turno_fim_id, resumo)
     SELECT ?1, COALESCE(MAX(indice_bloco), 0) + 1, ?2, ?3, ?4
     FROM resumos_bloco
     WHERE chat_id = ?1
     HAVING ?3 > COALESCE(MAX(turno_fim_id), 0)"
  sqlite_aux.executar(conn, sql, [
    chat,
    sqlight.int(turno_inicio_id),
    sqlight.int(turno_fim_id),
    sqlight.text(resumo),
  ])
}

fn montar_consulta_fts(consulta: String) -> String {
  let assert Ok(re) = regexp.from_string("[^\\p{L}\\p{N}]+")
  consulta
  |> string.lowercase
  |> regexp.replace(each: re, with: " ")
  |> string.split(" ")
  |> list.filter(fn(t) { string.length(t) >= 3 })
  |> list.unique
  |> list.take(8)
  |> list.map(fn(t) { "\"" <> t <> "\"" })
  |> string.join(" OR ")
}

fn buscar_blocos(
  conn: sqlight.Connection,
  chat_id: IdChat,
  consulta: String,
  limite: Int,
) -> Result(List(BlocoResumo), Erro) {
  use <- bool.guard(when: limite <= 0, return: Ok([]))
  let fts_query = montar_consulta_fts(consulta)
  use <- bool.guard(when: fts_query == "", return: Ok([]))
  let sql =
    "SELECT r.id, r.indice_bloco, r.turno_inicio_id, r.turno_fim_id, r.resumo, r.criado_em
     FROM resumos_bloco_fts f
     JOIN resumos_bloco r ON r.id = f.rowid
     WHERE resumos_bloco_fts MATCH ?1 AND r.chat_id = ?2
     ORDER BY bm25(resumos_bloco_fts)
     LIMIT ?3"
  sqlite_aux.consultar(
    conn,
    sql,
    [
      sqlight.text(fts_query),
      sqlight.text(id_chat.para_texto(chat_id)),
      sqlight.int(limite),
    ],
    bloco_decoder(),
  )
}

fn turno_com_id_decoder() -> decode.Decoder(#(Int, Turno)) {
  use id <- decode.then(decode.at([0], decode.int))
  use papel <- decode.then(decode.at([1], decode.string))
  use conteudo <- decode.then(decode.at([2], decode.string))
  let turno = case papel {
    "usuario" -> TurnoUsuario(conteudo)
    _ -> TurnoAssistente(conteudo)
  }
  decode.success(#(id, turno))
}

fn obter_turnos_abertos(
  conn: sqlight.Connection,
  chat_id: IdChat,
) -> Result(List(#(Int, Turno)), Erro) {
  let chat = sqlight.text(id_chat.para_texto(chat_id))
  let sql =
    "SELECT id, papel, conteudo
     FROM historico
     WHERE chat_id = ?1
       AND id > COALESCE((SELECT MAX(turno_fim_id) FROM resumos_bloco WHERE chat_id = ?1), 0)
     ORDER BY id ASC"
  sqlite_aux.consultar(conn, sql, [chat], turno_com_id_decoder())
}
