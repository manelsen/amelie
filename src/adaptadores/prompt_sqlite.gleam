// Adaptador SQLite para prompts nomeados por chat.

import adaptadores/sqlite_aux.{type Conexoes}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import gleam/dynamic/decode
import gleam/option.{type Option}
import portas/prompt_porta.{type PromptPorta, PromptPorta}
import sqlight

const schema =
  "CREATE TABLE IF NOT EXISTS prompts (
  chat_id TEXT NOT NULL,
  nome TEXT NOT NULL,
  texto TEXT NOT NULL,
  PRIMARY KEY (chat_id, nome)
)"

pub fn criar(conn: sqlight.Connection) -> PromptPorta {
  criar_par(sqlite_aux.uma(conn))
}

pub fn criar_par(conns: Conexoes) -> PromptPorta {
  let _ = sqlite_aux.aplicar_ddl(conns.escrita, "prompt", schema)
  PromptPorta(
    definir: fn(chat_id, nome, texto) {
      definir(conns.escrita, chat_id, nome, texto)
    },
    obter: fn(chat_id, nome) { obter(conns.leitura, chat_id, nome) },
    listar: fn(chat_id) { listar(conns.leitura, chat_id) },
    excluir: fn(chat_id, nome) { excluir(conns.escrita, chat_id, nome) },
  )
}

fn definir(
  conn: sqlight.Connection,
  chat_id: IdChat,
  nome: String,
  texto: String,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "INSERT INTO prompts (chat_id, nome, texto) VALUES (?, ?, ?)
     ON CONFLICT(chat_id, nome) DO UPDATE SET texto = excluded.texto",
    [
      sqlight.text(id_chat.para_texto(chat_id)),
      sqlight.text(nome),
      sqlight.text(texto),
    ],
  )
}

fn obter(
  conn: sqlight.Connection,
  chat_id: IdChat,
  nome: String,
) -> Result(Option(String), Erro) {
  sqlite_aux.consultar_primeiro(
    conn,
    "SELECT texto FROM prompts WHERE chat_id = ? AND nome = ?",
    [sqlight.text(id_chat.para_texto(chat_id)), sqlight.text(nome)],
    decode.at([0], decode.string),
  )
}

fn listar(
  conn: sqlight.Connection,
  chat_id: IdChat,
) -> Result(List(String), Erro) {
  sqlite_aux.consultar(
    conn,
    "SELECT nome FROM prompts WHERE chat_id = ? ORDER BY nome",
    [sqlight.text(id_chat.para_texto(chat_id))],
    decode.at([0], decode.string),
  )
}

fn excluir(
  conn: sqlight.Connection,
  chat_id: IdChat,
  nome: String,
) -> Result(Nil, Erro) {
  sqlite_aux.executar(
    conn,
    "DELETE FROM prompts WHERE chat_id = ? AND nome = ?",
    [sqlight.text(id_chat.para_texto(chat_id)), sqlight.text(nome)],
  )
}
