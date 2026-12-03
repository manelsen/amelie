import adaptadores/armazenamento_sqlite
import adaptadores/config_sqlite
import adaptadores/sqlite_aux
import adaptadores/usuario_sqlite
import adaptadores/video_contexto_sqlite
import dominio/config
import dominio/erro.{ErroBancoDados}
import dominio/video_contexto.{VideoContexto}
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleeunit/should
import helpers/fixtures
import shell/sistema
import simplifile
import sqlight

fn apagar_sqlite_temp(caminho: String) -> Nil {
  let _ = simplifile.delete(caminho)
  let _ = simplifile.delete(caminho <> "-wal")
  let _ = simplifile.delete(caminho <> "-shm")
  Nil
}

pub fn consultar_primeiro_e_contar_linhas_unit_test() {
  use conn <- sqlight.with_connection(":memory:")
  let assert Ok(Nil) =
    sqlite_aux.aplicar_ddl(
      conn,
      "teste",
      "CREATE TABLE itens (id INTEGER PRIMARY KEY, nome TEXT);",
    )

  sqlite_aux.consultar_primeiro(
    conn,
    "SELECT nome FROM itens WHERE id = ?",
    [sqlight.int(1)],
    decode.at([0], decode.string),
  )
  |> should.equal(Ok(None))

  sqlite_aux.executar(conn, "INSERT INTO itens (id, nome) VALUES (1, 'a')", [])
  |> should.be_ok

  sqlite_aux.consultar_primeiro(
    conn,
    "SELECT nome FROM itens WHERE id = ?",
    [sqlight.int(1)],
    decode.at([0], decode.string),
  )
  |> should.equal(Ok(Some("a")))

  sqlite_aux.contar_linhas(conn, "SELECT COUNT(*) FROM itens", [])
  |> should.equal(Ok(1))

  let assert Error(ErroBancoDados(_)) =
    sqlite_aux.contar_linhas(
      conn,
      "SELECT COUNT(*) FROM tabela_que_nao_existe",
      [],
    )
}

pub fn id_chat_opcional_decoder_aceita_valido_e_rejeita_invalido_test() {
  use conn <- sqlight.with_connection(":memory:")
  let assert Ok(Nil) =
    sqlight.exec(
      "CREATE TABLE chats (id TEXT); INSERT INTO chats VALUES ('tg:123'), ('invalido');",
      conn,
    )
  let assert Ok(linhas) =
    sqlite_aux.consultar(
      conn,
      "SELECT id FROM chats",
      [],
      sqlite_aux.id_chat_opcional_decoder(0),
    )
  linhas |> should.equal([Some(fixtures.id("tg:123")), None])
}

pub fn integracao_wal_leitura_escrita_e_concorrencia_returning_test() {
  let caminho =
    "/tmp/amelie_wal_test_" <> int.to_string(sistema.agora_ms()) <> ".sqlite"
  apagar_sqlite_temp(caminho)

  let assert Ok(conns) = sqlite_aux.abrir_par(caminho)
  conns.compartilhada |> should.be_false

  let arm = armazenamento_sqlite.criar_par(conns)
  arm.verificar() |> should.equal(Ok(Nil))

  // Confirma WAL na conexão de escrita e query_only na conexão de leitura.
  let assert Ok([modo]) =
    sqlite_aux.consultar(
      conns.escrita,
      "PRAGMA journal_mode;",
      [],
      decode.at([0], decode.string),
    )
  modo |> should.equal("wal")

  let assert Error(_) =
    sqlight.exec("CREATE TABLE proibido (x INT);", conns.leitura)

  // Valida todos os 5 booleans via sqlight.bool / sqlight.decode_bool.
  let cfg_p = config_sqlite.criar_par(conns)
  let chat = fixtures.id("5531999990000@s.whatsapp.net")
  let cfg_custom =
    config.Config(
      ..config.padrao(chat),
      audio_ativo: False,
      imagem_ativo: False,
      video_ativo: False,
      doc_ativo: False,
      legenda_ativo: True,
    )
  cfg_p.salvar(cfg_custom) |> should.be_ok
  cfg_p.obter(chat) |> should.equal(Ok(cfg_custom))

  // Escrita e leitura simultânea de usuários.
  let usr_p = usuario_sqlite.criar_par(conns)
  usr_p.registrar(chat) |> should.be_ok
  usr_p.contar() |> should.equal(Ok(1))

  // 10 processos concorrentes removendo o mesmo contexto: exatamente 1 leva a URI.
  let vid_p = video_contexto_sqlite.criar_par(conns)
  vid_p.salvar(VideoContexto(
    chat_id: chat,
    uri: "https://files/vid_unico",
    perguntas_restantes: 2,
    criado_em: 1000,
  ))
  |> should.be_ok

  let resultados = process.new_subject()
  list.each(list.repeat(Nil, 10), fn(_) {
    process.spawn(fn() { process.send(resultados, vid_p.remover(chat)) })
  })

  let coletados =
    list.map(list.repeat(Nil, 10), fn(_) {
      let assert Ok(res) = process.receive(resultados, 2000)
      res
    })

  let com_uri =
    list.count(coletados, fn(r) { r == Ok(Some("https://files/vid_unico")) })
  let vazios = list.count(coletados, fn(r) { r == Ok(None) })
  com_uri |> should.equal(1)
  vazios |> should.equal(9)

  sqlite_aux.fechar_par(conns)
  apagar_sqlite_temp(caminho)
}
