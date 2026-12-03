import dominio/mensagem.{Imagem, Mensagem}
import gleam/erlang/process
import gleam/int
import gleam/option.{Some}
import gleeunit/should
import helpers/env
import helpers/fixtures
import helpers/portas_fake
import portas/ponte_porta.{Webhook}
import shell/fila_atrasadas
import shell/receptor_whatsapp
import shell/sistema
import shell/tratador/base
import simplifile

pub fn atrasada_com_midia_fica_em_disco_ate_a_vez_dela_test() {
  let dir = "/tmp/amelie_test_wa_atrasada_" <> int.to_string(sistema.agora_ms())
  let _ = simplifile.delete(dir)
  let assert Ok(Nil) = simplifile.create_directory_all(dir)
  let assert Ok(Nil) = simplifile.set_permissions_octal(dir, 0o700)

  use <- env.com_variavel("MEDIA_TEMP_DIR", dir)

  let assert Ok(atrasadas) = fila_atrasadas.iniciar()
  let iniciou_bloqueio = process.new_subject()

  fila_atrasadas.enfileirar(atrasadas, fn() {
    let liberar = process.new_subject()
    process.send(iniciou_bloqueio, liberar)
    let assert Ok(Nil) = process.receive(liberar, 2000)
    Nil
  })
  let assert Ok(liberar) = process.receive(iniciou_bloqueio, 1000)

  let arquivo = dir <> "/amelie_midia_atrasada.jpg"
  let assert Ok(Nil) = simplifile.write_bits(arquivo, <<255, 216, 255, 0>>)

  let envios = process.new_subject()
  let portas =
    base.Portas(
      ..portas_fake.portas_ok(fixtures.config_padrao(), "imagem atrasada ok"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
    )

  let timestamp_atrasado = sistema.agora_s() - 3600
  fila_atrasadas.e_atrasada(timestamp_atrasado, sistema.agora_s())
  |> should.be_true

  let msg =
    Mensagem(
      ..fixtures.mensagem_imagem(),
      corpo: Imagem(mime: "image/jpeg", dados: <<>>),
      timestamp: timestamp_atrasado,
    )
  receptor_whatsapp.despachar(
    Webhook(msg: msg, arquivo: Some(arquivo)),
    portas,
    atrasadas,
  )

  // Enquanto a fila está ocupada, a mídia não é carregada para RAM nem removida
  // do spool em disco.
  process.sleep(30)
  simplifile.is_file(arquivo) |> should.equal(Ok(True))

  process.send(liberar, Nil)

  let assert Ok(#(_chat_id, texto)) = process.receive(envios, 3000)
  texto |> should.equal("imagem atrasada ok")
  simplifile.is_file(arquivo) |> should.equal(Ok(False))

  let _ = simplifile.delete(dir)
  Nil
}
