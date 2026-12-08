// adaptadores/spammer_sqlite.gleam
// Adaptador SQLite para auditoria persistente de incidentes de spam e rate limit.

import adaptadores/sqlite_aux.{type Conexoes}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/spammer.{
  type IncidenteSpam, type ResumoSpammer, IncidenteSpam, ResumoSpammer,
}
import gleam/dynamic/decode
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import portas/spammer_porta.{type SpammerPorta, SpammerPorta}
import sqlight

const schema =
  "CREATE TABLE IF NOT EXISTS incidentes_spam (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  chat_id TEXT NOT NULL,
  remetente TEXT NOT NULL,
  telefone TEXT NOT NULL,
  motivo TEXT NOT NULL,
  strike INTEGER NOT NULL,
  criado_em INTEGER NOT NULL DEFAULT (unixepoch())
);
CREATE INDEX IF NOT EXISTS idx_incidentes_spam_telefone ON incidentes_spam(telefone);
CREATE INDEX IF NOT EXISTS idx_incidentes_spam_criado_em ON incidentes_spam(criado_em);
CREATE TABLE IF NOT EXISTS banimentos (
  alvo TEXT PRIMARY KEY,
  motivo TEXT NOT NULL DEFAULT '',
  criado_em INTEGER NOT NULL DEFAULT (unixepoch())
);"

pub fn criar(conn: sqlight.Connection) -> SpammerPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> SpammerPorta {
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "spammer", schema)
  SpammerPorta(
    registrar: fn(chat_id, remetente, telefone, motivo, strike) {
      registrar(conns.escrita, chat_id, remetente, telefone, motivo, strike)
    },
    listar_recentes: fn(limite) { listar_recentes(conns.leitura, limite) },
    listar_top: fn(limite) { listar_top(conns.leitura, limite) },
    contar: fn() { contar(conns.leitura) },
    banir: fn(alvo, motivo) { banir(conns.escrita, alvo, motivo) },
    desbanir: fn(alvo) { desbanir(conns, alvo) },
    listar_banidos: fn() { listar_banidos(conns.leitura) },
  )
}

fn registrar(
  conn: sqlight.Connection,
  chat_id: IdChat,
  remetente: IdChat,
  telefone: String,
  motivo: String,
  strike: Int,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "INSERT INTO incidentes_spam (chat_id, remetente, telefone, motivo, strike, criado_em)
     VALUES (?, ?, ?, ?, ?, unixepoch())",
    [
      sqlight.text(id_chat.para_texto(chat_id)),
      sqlight.text(id_chat.para_texto(remetente)),
      sqlight.text(telefone),
      sqlight.text(motivo),
      sqlight.int(strike),
    ],
  )
}

fn listar_recentes(
  conn: sqlight.Connection,
  limite: Int,
) -> Result(List(IncidenteSpam), Erro) {
  sqlite_aux.consultar(
    conn,
    "SELECT id, chat_id, remetente, telefone, motivo, strike, criado_em
     FROM incidentes_spam
     ORDER BY criado_em DESC, id DESC
     LIMIT ?",
    [sqlight.int(limite)],
    decoder_incidente(),
  )
  // Linha com ID ilegível fica de fora em vez de derrubar a listagem.
  |> result.map(option.values)
}

fn listar_top(
  conn: sqlight.Connection,
  limite: Int,
) -> Result(List(ResumoSpammer), Erro) {
  sqlite_aux.consultar(
    conn,
    "SELECT telefone, COUNT(*) as total, MAX(strike) as ultimo_strike, MAX(criado_em) as ultimo_em
     FROM incidentes_spam
     GROUP BY telefone
     ORDER BY total DESC, ultimo_em DESC
     LIMIT ?",
    [sqlight.int(limite)],
    decoder_resumo(),
  )
}

fn contar(conn: sqlight.Connection) -> Result(Int, Erro) {
  sqlite_aux.contar_linhas(conn, "SELECT COUNT(*) FROM incidentes_spam", [])
}

fn banir(
  conn: sqlight.Connection,
  alvo: String,
  motivo: String,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "INSERT OR REPLACE INTO banimentos (alvo, motivo, criado_em)
     VALUES (?, ?, unixepoch())",
    [sqlight.text(string.trim(alvo)), sqlight.text(motivo)],
  )
}

fn listar_banidos(conn: sqlight.Connection) -> Result(List(String), Erro) {
  sqlite_aux.consultar(
    conn,
    "SELECT alvo FROM banimentos ORDER BY criado_em DESC, alvo ASC",
    [],
    decode.at([0], decode.string),
  )
}

fn desbanir(conns: Conexoes, alvo: String) -> Result(Bool, Erro) {
  use banidos <- result.try(listar_banidos(conns.leitura))
  let correspondentes =
    list.filter(banidos, id_chat.alvos_equivalentes(_, alvo))
  case correspondentes {
    [] -> Ok(False)
    alvos -> {
      use _ <- result.try(
        list.try_each(alvos, fn(salvo) {
          sqlite_aux.executar(
            conns.escrita,
            "DELETE FROM banimentos WHERE alvo = ?",
            [sqlight.text(salvo)],
          )
        }),
      )
      Ok(True)
    }
  }
}

fn decoder_incidente() -> decode.Decoder(option.Option(IncidenteSpam)) {
  use id <- decode.then(decode.at([0], decode.int))
  use chat_opt <- decode.then(sqlite_aux.id_chat_opcional_decoder(1))
  use remetente_opt <- decode.then(sqlite_aux.id_chat_opcional_decoder(2))
  case chat_opt, remetente_opt {
    Some(chat_id), Some(remetente) ->
      decoder_incidente_resto(id, chat_id, remetente) |> decode.map(Some)
    _, _ -> decode.success(None)
  }
}

fn decoder_incidente_resto(
  id: Int,
  chat_id: IdChat,
  remetente: IdChat,
) -> decode.Decoder(IncidenteSpam) {
  use telefone <- decode.then(decode.at([3], decode.string))
  use motivo <- decode.then(decode.at([4], decode.string))
  use strike <- decode.then(decode.at([5], decode.int))
  use criado_em <- decode.then(decode.at([6], decode.int))
  decode.success(IncidenteSpam(
    id: id,
    chat_id: chat_id,
    remetente: remetente,
    telefone: telefone,
    motivo: motivo,
    strike: strike,
    criado_em: criado_em,
  ))
}

fn decoder_resumo() -> decode.Decoder(ResumoSpammer) {
  use telefone <- decode.then(decode.at([0], decode.string))
  use total <- decode.then(decode.at([1], decode.int))
  use ultimo_strike <- decode.then(decode.at([2], decode.int))
  use ultimo_em <- decode.then(decode.at([3], decode.int))
  decode.success(ResumoSpammer(
    telefone: telefone,
    total_incidentes: total,
    ultimo_strike: ultimo_strike,
    ultimo_incidente_em: ultimo_em,
  ))
}
