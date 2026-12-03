// adaptadores/video_contexto_sqlite.gleam
// Adaptador SQLite para gerenciar o contexto temporário de vídeos recentes.

import adaptadores/sqlite_aux.{type Conexoes}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/video_contexto.{type VideoContexto, VideoContexto}
import gleam/dynamic/decode
import gleam/option.{type Option}
import gleam/result
import portas/video_contexto_porta.{type VideoContextoPorta, VideoContextoPorta}
import sqlight

const schema =
  "CREATE TABLE IF NOT EXISTS video_contexto (
  chat_id TEXT PRIMARY KEY,
  uri TEXT NOT NULL,
  perguntas_restantes INTEGER NOT NULL DEFAULT 2,
  criado_em INTEGER NOT NULL DEFAULT (unixepoch())
);
CREATE INDEX IF NOT EXISTS idx_video_contexto_criado_em ON video_contexto(criado_em);"

pub fn criar(conn: sqlight.Connection) -> VideoContextoPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> VideoContextoPorta {
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "video_contexto", schema)
  VideoContextoPorta(
    obter: fn(chat_id) { obter(conns.leitura, chat_id) },
    salvar: fn(ctx) { salvar(conns.escrita, ctx) },
    decrementar_perguntas: fn(chat_id) {
      decrementar_perguntas(conns.escrita, chat_id)
    },
    remover: fn(chat_id) { remover(conns.escrita, chat_id) },
    limpar_expirados: fn(antes_de) { limpar_expirados(conns.escrita, antes_de) },
  )
}

fn decoder_contexto(chat_id: IdChat) -> decode.Decoder(VideoContexto) {
  use uri <- decode.then(decode.at([0], decode.string))
  use perguntas <- decode.then(decode.at([1], decode.int))
  use criado_em <- decode.then(decode.at([2], decode.int))
  decode.success(VideoContexto(
    chat_id: chat_id,
    uri: uri,
    perguntas_restantes: perguntas,
    criado_em: criado_em,
  ))
}

fn obter(
  conn: sqlight.Connection,
  chat_id: IdChat,
) -> Result(Option(VideoContexto), Erro) {
  sqlite_aux.consultar_primeiro(
    conn,
    "SELECT uri, perguntas_restantes, criado_em
     FROM video_contexto
     WHERE chat_id = ?
     LIMIT 1",
    [sqlight.text(id_chat.para_texto(chat_id))],
    decoder_contexto(chat_id),
  )
}

fn salvar(conn: sqlight.Connection, ctx: VideoContexto) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "INSERT INTO video_contexto (chat_id, uri, perguntas_restantes, criado_em)
     VALUES (?, ?, ?, ?)
     ON CONFLICT(chat_id) DO UPDATE SET
       uri = excluded.uri,
       perguntas_restantes = excluded.perguntas_restantes,
       criado_em = excluded.criado_em;",
    [
      sqlight.text(id_chat.para_texto(ctx.chat_id)),
      sqlight.text(ctx.uri),
      sqlight.int(ctx.perguntas_restantes),
      sqlight.int(ctx.criado_em),
    ],
  )
}

fn decrementar_perguntas(
  conn: sqlight.Connection,
  chat_id: IdChat,
) -> Result(Int, Erro) {
  sqlite_aux.consultar_primeiro(
    conn,
    "UPDATE video_contexto
     SET perguntas_restantes = MAX(0, perguntas_restantes - 1)
     WHERE chat_id = ?
     RETURNING perguntas_restantes;",
    [sqlight.text(id_chat.para_texto(chat_id))],
    decode.at([0], decode.int),
  )
  |> result.map(option.unwrap(_, 0))
}

fn remover(
  conn: sqlight.Connection,
  chat_id: IdChat,
) -> Result(Option(String), Erro) {
  sqlite_aux.consultar_primeiro(
    conn,
    "DELETE FROM video_contexto
     WHERE chat_id = ?
     RETURNING uri;",
    [sqlight.text(id_chat.para_texto(chat_id))],
    decode.at([0], decode.string),
  )
}

fn limpar_expirados(
  conn: sqlight.Connection,
  antes_de: Int,
) -> Result(List(String), Erro) {
  sqlite_aux.consultar(
    conn,
    "DELETE FROM video_contexto
     WHERE criado_em < ?
     RETURNING uri;",
    [sqlight.int(antes_de)],
    decode.at([0], decode.string),
  )
}
