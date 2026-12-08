import adaptadores/cliente_http
import adaptadores/historico_sqlite
import dominio/mensagem.{TurnoAssistente, TurnoUsuario}
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/string
import gleeunit/should
import helpers/fixtures
import shell/selador_bloco
import sqlight

pub fn selar_agora_nao_sela_abaixo_do_limiar_test() {
  use conn <- sqlight.with_connection("file:selador_baixo?mode=memory")
  let hist = historico_sqlite.criar(conn)
  let chat = fixtures.id("selador_baixo@c.us")

  hist.adicionar(chat, [TurnoUsuario("oi"), TurnoAssistente("olá")])
  |> should.be_ok

  selador_bloco.selar_agora(chat, hist, fn(_) { Ok("resumo") })
  |> should.equal(Ok(False))
  hist.obter_blocos(chat) |> should.equal(Ok([]))
}

pub fn selar_agora_sela_bloco_quando_atinge_limiar_test() {
  use conn <- sqlight.with_connection("file:selador_ok?mode=memory")
  let hist = historico_sqlite.criar(conn)
  let chat = fixtures.id("selador_ok@c.us")

  // 5 pares = 10 turnos abertos (atinge limiar_turnos_bloco = 10)
  int.range(from: 1, to: 6, with: Nil, run: fn(_, i) {
    let s = int.to_string(i)
    let _ =
      hist.adicionar(chat, [
        TurnoUsuario("pergunta " <> s),
        TurnoAssistente("resposta " <> s),
      ])
    Nil
  })

  selador_bloco.selar_agora(chat, hist, fn(prompt) {
    string.contains(prompt, "pergunta 1") |> should.be_true
    Ok("Resumo consolidado dos turnos 1 a 5.")
  })
  |> should.equal(Ok(True))

  let assert Ok(blocos) = hist.obter_blocos(chat)
  list.length(blocos) |> should.equal(1)
  let assert Ok(b) = list.first(blocos)
  b.indice_bloco |> should.equal(1)
  b.resumo |> should.equal("Resumo consolidado dos turnos 1 a 5.")

  // Todos os 10 turnos foram selados: nenhum turno aberto restante.
  hist.obter_turnos_abertos(chat) |> should.equal(Ok([]))
}

pub fn selar_se_necessario_evita_chamadas_concorrentes_duplicadas_test() {
  use conn <- sqlight.with_connection("file:selador_trava?mode=memory")
  let hist = historico_sqlite.criar(conn)
  let chat = fixtures.id("selador_trava@c.us")

  int.range(from: 1, to: 6, with: Nil, run: fn(_, i) {
    let s = int.to_string(i)
    let _ =
      hist.adicionar(chat, [
        TurnoUsuario("p" <> s),
        TurnoAssistente("r" <> s),
      ])
    Nil
  })

  let chamadas = process.new_subject()
  let gerar = fn(_) {
    process.send(chamadas, Nil)
    process.sleep(80)
    Ok("Resumo único")
  }

  selador_bloco.selar_se_necessario(chat, hist, gerar)
  selador_bloco.selar_se_necessario(chat, hist, gerar)

  // Apenas 1 chamada de LLM deve ocorrer; a segunda encontra a trava ocupada.
  process.receive(chamadas, 1000) |> should.be_ok
  process.receive(chamadas, 200) |> should.be_error
}

pub fn timeout_selagem_comporta_timeout_ia_e_fallback_flex_test() {
  { selador_bloco.timeout_selagem_ms >= cliente_http.timeout_ia_ms }
  |> should.be_true
  selador_bloco.timeout_selagem_ms |> should.equal(180_000)
}
