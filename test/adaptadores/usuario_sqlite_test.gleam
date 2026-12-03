import adaptadores/usuario_sqlite
import dominio/erro.{ErroBancoDados}
import gleeunit/should
import helpers/fixtures
import sqlight

pub fn registrar_contar_e_listar_pulando_id_ilegivel_test() {
  use conn <- sqlight.with_connection("file:usuario_sqlite_test?mode=memory")
  let porta = usuario_sqlite.criar(conn)

  porta.contar() |> should.equal(Ok(0))

  let u1 = fixtures.id("5531999990000@s.whatsapp.net")
  let u2 = fixtures.id("tg:12345")
  porta.registrar(u1) |> should.be_ok
  porta.registrar(u2) |> should.be_ok
  // Re-registro faz upsert sem duplicar.
  porta.registrar(u1) |> should.be_ok

  let assert Ok(Nil) =
    sqlight.exec(
      "INSERT INTO usuarios (chat_id, last_seen) VALUES ('invalido', 1);",
      conn,
    )

  porta.contar() |> should.equal(Ok(3))
  let assert Ok(lista) = porta.listar()
  lista |> should.equal([u1, u2])
}

pub fn contar_propaga_erro_de_banco_em_tabela_ausente_test() {
  use conn <- sqlight.with_connection("file:usuario_erro_contar?mode=memory")
  let porta = usuario_sqlite.criar(conn)
  let assert Ok(Nil) = sqlight.exec("DROP TABLE usuarios;", conn)

  let assert Error(ErroBancoDados(_)) = porta.contar()
}
