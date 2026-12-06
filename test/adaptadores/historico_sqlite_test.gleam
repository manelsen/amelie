import adaptadores/historico_sqlite
import dominio/mensagem.{TurnoAssistente, TurnoUsuario}
import gleam/erlang/process
import gleam/int
import gleam/list
import gleeunit/should
import helpers/fixtures
import sqlight

pub fn adicionar_e_obter_em_ordem_test() {
  use conn <- sqlight.with_connection("file:hist_ordem?mode=memory")
  let porta = historico_sqlite.criar(conn)
  let chat = fixtures.id("chat_ordem@c.us")

  porta.adicionar(chat, [TurnoUsuario("oi")]) |> should.be_ok
  porta.adicionar(chat, [TurnoAssistente("olá")]) |> should.be_ok

  porta.obter(chat)
  |> should.equal(Ok([TurnoUsuario("oi"), TurnoAssistente("olá")]))
}

pub fn guarda_so_os_turnos_mais_novos_de_cada_chat_test() {
  use conn <- sqlight.with_connection("file:hist_poda?mode=memory")
  let porta = historico_sqlite.criar(conn)
  let chat = fixtures.id("chat_poda@c.us")
  let outro = fixtures.id("chat_outro@c.us")
  let teto = historico_sqlite.turnos_guardados_por_chat

  porta.adicionar(outro, [TurnoUsuario("não some")]) |> should.be_ok
  int.range(from: 1, to: teto + 6, with: Nil, run: fn(_, i) {
    porta.adicionar(chat, [TurnoUsuario(int.to_string(i))]) |> should.be_ok
    Nil
  })

  let assert Ok(turnos) = porta.obter(chat)
  list.length(turnos) |> should.equal(teto)
  list.first(turnos) |> should.equal(Ok(TurnoUsuario("6")))
  list.last(turnos)
  |> should.equal(Ok(TurnoUsuario(int.to_string(teto + 5))))
  // A poda é por chat: os outros ficam intactos.
  porta.obter(outro) |> should.equal(Ok([TurnoUsuario("não some")]))
}

// Pergunta e resposta gravadas juntas não se entrelaçam com as de outra
// conversa do mesmo chat, mesmo com processos concorrentes na conexão.
pub fn pares_concorrentes_nao_se_entrelacam_test() {
  use conn <- sqlight.with_connection("file:hist_pares?mode=memory")
  let porta = historico_sqlite.criar(conn)
  let chat = fixtures.id("chat_pares@c.us")
  let prontos = process.new_subject()
  let n = 40

  int.range(from: 1, to: n + 1, with: Nil, run: fn(_, i) {
    let s = int.to_string(i)
    process.spawn_unlinked(fn() {
      let r =
        porta.adicionar(chat, [
          TurnoUsuario("p" <> s),
          TurnoAssistente("r" <> s),
        ])
      process.send(prontos, r)
    })
    Nil
  })
  int.range(from: 1, to: n + 1, with: Nil, run: fn(_, _) {
    let assert Ok(Ok(Nil)) = process.receive(prontos, 5000)
    Nil
  })

  let assert Ok(turnos) = porta.obter(chat)
  list.length(turnos) |> should.equal(2 * n)
  list.sized_chunk(turnos, 2)
  |> list.each(fn(par) {
    case par {
      [TurnoUsuario("p" <> a), TurnoAssistente("r" <> b)] ->
        a |> should.equal(b)
      _ -> panic as "par fora de ordem"
    }
  })
}

pub fn lista_vazia_nao_grava_nada_test() {
  use conn <- sqlight.with_connection("file:hist_vazia?mode=memory")
  let porta = historico_sqlite.criar(conn)
  let chat = fixtures.id("chat_vazio@c.us")

  porta.adicionar(chat, []) |> should.be_ok
  porta.obter(chat) |> should.equal(Ok([]))
}

pub fn blocos_resumo_turnos_abertos_e_busca_fts5_test() {
  use conn <- sqlight.with_connection("file:hist_fts5?mode=memory")
  let porta = historico_sqlite.criar(conn)
  let chat = fixtures.id("chat_fts@c.us")
  let outro = fixtures.id("chat_outro_fts@c.us")

  porta.adicionar(chat, [
    TurnoUsuario("Oi, quero estudar frações equivalentes."),
    TurnoAssistente("Claro, vamos começar com exemplos de frações."),
    TurnoUsuario("E depois vamos revisar história do Brasil."),
    TurnoAssistente("Combinado!"),
  ])
  |> should.be_ok

  let assert Ok(abertos1) = porta.obter_turnos_abertos(chat)
  list.length(abertos1) |> should.equal(4)
  let assert Ok(#(id1, _)) = list.first(abertos1)
  let assert Ok(#(id2, _)) = list.drop(abertos1, 1) |> list.first

  // Sela bloco 1 cobrindo os 2 primeiros turnos.
  porta.salvar_bloco(
    chat,
    id1,
    id2,
    "Estudo de matemática sobre frações equivalentes e simplificação.",
  )
  |> should.be_ok

  // Selagem duplicada com mesmo turno_fim_id é idempotente.
  porta.salvar_bloco(chat, id1, id2, "Duplicado ignorado") |> should.be_ok
  let assert Ok(blocos) = porta.obter_blocos(chat)
  list.length(blocos) |> should.equal(1)

  // Só os 2 turnos posteriores seguem abertos.
  let assert Ok(abertos2) = porta.obter_turnos_abertos(chat)
  list.length(abertos2) |> should.equal(2)

  // Sela bloco em outro chat para garantir isolamento.
  porta.salvar_bloco(outro, 1, 2, "Frações equivalentes em outro chat.")
  |> should.be_ok

  // Busca FTS5 sem acento ("fracoes") encontra só o bloco do chat certo.
  let assert Ok(encontrados) =
    porta.buscar_blocos(chat, "como faz fracoes?! \"AND\" *", 2)
  list.length(encontrados) |> should.equal(1)
  let assert Ok(primeiro) = list.first(encontrados)
  primeiro.indice_bloco |> should.equal(1)

  // Limpar apaga histórico, blocos e índice FTS5.
  porta.limpar(chat) |> should.be_ok
  porta.obter_blocos(chat) |> should.equal(Ok([]))
  porta.buscar_blocos(chat, "fracoes", 2) |> should.equal(Ok([]))
}
