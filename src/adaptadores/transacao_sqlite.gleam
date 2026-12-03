import adaptadores/sqlite_aux.{type Conexoes}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/transacao as t
import gleam/dynamic/decode
import gleam/int
import gleam/list
import gleam/option.{Some}
import gleam/result
import logging
import portas/transacao_porta
import sqlight

const schema =
  "CREATE TABLE IF NOT EXISTS transacoes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  chat_id TEXT NOT NULL,
  remetente TEXT NOT NULL,
  tipo TEXT NOT NULL,
  conteudo TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pendente',
  criado_em INTEGER NOT NULL DEFAULT (unixepoch()),
  atualizado_em INTEGER,
  tentativas INTEGER NOT NULL DEFAULT 0,
  erro TEXT
)"

const schema_idx =
  "CREATE INDEX IF NOT EXISTS idx_transacoes_chat_status
  ON transacoes (chat_id, status)"

const schema_idx_pendentes =
  "CREATE INDEX IF NOT EXISTS idx_transacoes_pendentes
  ON transacoes (status, tentativas) WHERE status != 'entregue' AND status != 'descartada'"

const schema_msg_recebidas =
  "CREATE TABLE IF NOT EXISTS mensagens_recebidas (
  message_id TEXT PRIMARY KEY,
  recebido_em INTEGER NOT NULL DEFAULT (unixepoch())
)"

pub fn criar(conn: sqlight.Connection) -> transacao_porta.TransacaoPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> transacao_porta.TransacaoPorta {
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "transacao", schema)
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "transacao_idx", schema_idx)
  let _ =
    sqlite_aux.aplicar_ddl(
      conns.escrita,
      "transacao_idx_pendentes",
      schema_idx_pendentes,
    )
  let _ =
    sqlite_aux.aplicar_ddl(
      conns.escrita,
      "transacao_msg_recebidas",
      schema_msg_recebidas,
    )
  transacao_porta.TransacaoPorta(
    registrar: fn(tx) { registrar(conns.escrita, tx) },
    atualizar_status: fn(id, status) {
      atualizar_status(conns.escrita, id, status)
    },
    atualizar_erro: fn(id, erro_msg, tentativas) {
      atualizar_erro(conns.escrita, id, erro_msg, tentativas)
    },
    obter_pendentes: fn() { obter_pendentes(conns) },
    marcar_entregue: fn(id) { marcar_entregue(conns.escrita, id) },
    limpar_antigas: fn() { limpar_antigas(conns.escrita) },
    foi_recebida: fn(chat_id, msg_id) {
      foi_recebida(conns.leitura, chave_recebida(chat_id, msg_id))
    },
    marcar_recebida: fn(chat_id, msg_id) {
      marcar_recebida(conns.escrita, chave_recebida(chat_id, msg_id))
    },
  )
}

fn registrar(
  conn: sqlight.Connection,
  tx: t.Transacao,
) -> Result(t.Transacao, Erro) {
  let sql =
    "INSERT INTO transacoes (chat_id, remetente, tipo, conteudo, status, tentativas)
     VALUES (?, ?, ?, ?, ?, ?)
     RETURNING id"

  // RETURNING no próprio INSERT: um last_insert_rowid() separado devolveria o
  // id de outra transação se o INSERT falhasse.
  sqlite_aux.consultar(
    conn,
    sql,
    [
      sqlight.text(id_chat.para_texto(tx.chat_id)),
      sqlight.text(tx.remetente),
      sqlight.text(tx.tipo),
      sqlight.text(tx.conteudo),
      sqlight.text(t.status_para_string(tx.status)),
      sqlight.int(tx.tentativas),
    ],
    decode.at([0], decode.int),
  )
  |> result.map(fn(ids) {
    case ids {
      [id, ..] -> t.Transacao(..tx, id: Some(id))
      _ -> tx
    }
  })
}

fn atualizar_status(
  conn: sqlight.Connection,
  id: Int,
  status: t.StatusTransacao,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "UPDATE transacoes 
     SET status = ?, atualizado_em = unixepoch() 
     WHERE id = ?",
    [sqlight.text(t.status_para_string(status)), sqlight.int(id)],
  )
}

fn atualizar_erro(
  conn: sqlight.Connection,
  id: Int,
  erro_msg: String,
  tentativas: Int,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "UPDATE transacoes 
     SET status = 'falha', erro = ?, tentativas = ?, atualizado_em = unixepoch() 
     WHERE id = ?",
    [sqlight.text(erro_msg), sqlight.int(tentativas), sqlight.int(id)],
  )
}

/// Segundos que uma transação nova, sem nenhuma falha registrada, fica fora
/// da fila offline: é o envio dela que ainda está em andamento.
pub const espera_envio_em_voo_s = 60

fn obter_pendentes(conns: Conexoes) -> Result(List(t.Transacao), Erro) {
  let sql =
    "SELECT id, chat_id, remetente, tipo, conteudo, status, criado_em, atualizado_em, tentativas, erro
     FROM transacoes 
     WHERE status != 'entregue' AND status != 'descartada'
       AND (erro IS NOT NULL OR tentativas > 0 OR criado_em <= unixepoch() - ?)
     ORDER BY criado_em ASC, id ASC"

  use linhas <- result.try(sqlite_aux.consultar(
    conns.leitura,
    sql,
    [sqlight.int(espera_envio_em_voo_s)],
    linha_decoder(),
  ))
  // result.partition devolve as listas invertidas; a ordem da consulta é a
  // ordem de reenvio (partes de uma resposta longa, uma depois da outra).
  let #(validas_invertidas, ilegiveis) = result.partition(linhas)
  let validas = list.reverse(validas_invertidas)
  // Uma linha com chat_id ilegível derrubava a consulta inteira, todo ciclo.
  // Sai da fila como descartada; as outras seguem.
  list.each(ilegiveis, fn(id) {
    logging.log(
      logging.Warning,
      "Transação " <> int.to_string(id) <> " com chat_id ilegível; descartada",
    )
    case
      descartar(conns.escrita, id, "chat_id ilegível (descarte definitivo)")
    {
      Ok(Nil) -> Nil
      Error(e) ->
        logging.log(
          logging.Error,
          "Falha ao descartar transação "
            <> int.to_string(id)
            <> ": "
            <> erro.descricao(e),
        )
    }
  })
  Ok(validas)
}

// Uma escrita só: duas deixariam a linha em 'falha', de volta à fila, se a
// segunda não passasse.
fn descartar(
  conn: sqlight.Connection,
  id: Int,
  motivo: String,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "UPDATE transacoes
     SET status = 'descartada', erro = ?, tentativas = 0, atualizado_em = unixepoch()
     WHERE id = ?",
    [sqlight.text(motivo), sqlight.int(id)],
  )
}

/// Consulta transações de um chat específico diretamente no SQLite.
/// Mantida fora da `TransacaoPorta` e usada na suíte de integração.
pub fn obter_por_chat(
  conn: sqlight.Connection,
  chat_id: IdChat,
) -> Result(List(t.Transacao), Erro) {
  let sql =
    "SELECT id, chat_id, remetente, tipo, conteudo, status, criado_em, atualizado_em, tentativas, erro
     FROM transacoes 
     WHERE chat_id = ?
     ORDER BY criado_em DESC
     LIMIT 50"

  sqlite_aux.consultar(
    conn,
    sql,
    [sqlight.text(id_chat.para_texto(chat_id))],
    linha_decoder(),
  )
  |> result.map(result.values)
}

fn marcar_entregue(conn: sqlight.Connection, id: Int) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "UPDATE transacoes 
     SET status = 'entregue', atualizado_em = unixepoch() 
     WHERE id = ?",
    [sqlight.int(id)],
  )
}

// Remove transações entregues ou descartadas com mais de 7 dias,
// remove mensagens recebidas para deduplicação com mais de 7 dias,
// e executa checkpoint do WAL e otimização de índices do SQLite.
fn limpar_antigas(conn: sqlight.Connection) -> Result(Nil, Erro) {
  let sql_transacoes =
    "DELETE FROM transacoes
     WHERE status IN ('entregue', 'descartada')
       AND criado_em < unixepoch() - 7 * 24 * 60 * 60"

  let sql_msg_recebidas =
    "DELETE FROM mensagens_recebidas
     WHERE recebido_em < unixepoch() - 7 * 24 * 60 * 60"

  use _ <- result.try(sqlite_aux.executar(conn, sql_transacoes, []))
  use _ <- result.try(sqlite_aux.executar(conn, sql_msg_recebidas, []))

  executar_pragma_manutencao(conn, "PRAGMA wal_checkpoint(TRUNCATE);")
  executar_pragma_manutencao(conn, "PRAGMA optimize;")

  Ok(Nil)
}

fn executar_pragma_manutencao(conn: sqlight.Connection, pragma: String) -> Nil {
  case sqlight.exec(pragma, conn) {
    Ok(Nil) -> Nil
    Error(e) ->
      logging.log(
        logging.Warning,
        "Manutenção SQLite (" <> pragma <> ") falhou: " <> e.message,
      )
  }
}

/// Linha da tabela: Error(id) quando o chat_id não pode ser lido, para uma
/// linha ruim não derrubar a consulta toda.
fn linha_decoder() -> decode.Decoder(Result(t.Transacao, Int)) {
  use id <- decode.then(decode.at([0], decode.int))
  use chat_texto <- decode.then(decode.at([1], decode.string))
  case id_chat.de_texto(chat_texto) {
    Ok(chat_id) -> transacao_decoder(id, chat_id) |> decode.map(Ok)
    Error(Nil) -> decode.success(Error(id))
  }
}

fn transacao_decoder(id: Int, chat_id: IdChat) -> decode.Decoder(t.Transacao) {
  use remetente <- decode.then(decode.at([2], decode.string))
  use tipo <- decode.then(decode.at([3], decode.string))
  use conteudo <- decode.then(decode.at([4], decode.string))
  use status_str <- decode.then(decode.at([5], decode.string))
  use criado_em <- decode.then(decode.at([6], decode.int))
  use atualizado_em <- decode.then(decode.at([7], decode.optional(decode.int)))
  use tentativas <- decode.then(decode.at([8], decode.int))
  use erro <- decode.then(decode.at([9], decode.optional(decode.string)))
  decode.success(t.Transacao(
    id: Some(id),
    chat_id: chat_id,
    remetente: remetente,
    tipo: tipo,
    conteudo: conteudo,
    status: t.string_para_status(status_str),
    criado_em: criado_em,
    atualizado_em: atualizado_em,
    tentativas: tentativas,
    erro: erro,
  ))
}

/// Chave da deduplicação. O ID do WhatsApp é único globalmente e fica puro,
/// como sempre foi gravado. O do Telegram é um contador por chat (a mensagem
/// 42 existe em todo chat), então leva o chat junto.
fn chave_recebida(chat_id: IdChat, message_id: String) -> String {
  case id_chat.canal(chat_id) {
    id_chat.CanalWhatsapp -> message_id
    id_chat.CanalTelegram -> id_chat.para_texto(chat_id) <> "/" <> message_id
  }
}

// Verifica se uma mensagem já foi processada (deduplicação para history sync).
fn foi_recebida(
  conn: sqlight.Connection,
  message_id: String,
) -> Result(Bool, Erro) {
  sqlite_aux.consultar_primeiro(
    conn,
    "SELECT 1 FROM mensagens_recebidas WHERE message_id = ? LIMIT 1",
    [sqlight.text(message_id)],
    decode.at([0], decode.int),
  )
  |> result.map(option.is_some)
}

// Marca uma mensagem como recebida (INSERT OR IGNORE — idempotente).
fn marcar_recebida(
  conn: sqlight.Connection,
  message_id: String,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "INSERT OR IGNORE INTO mensagens_recebidas (message_id) VALUES (?)",
    [sqlight.text(message_id)],
  )
}
