// Testes do encerramento gracioso da árvore de supervisão e do handler de sinais.

import gleam/erlang/atom
import gleam/erlang/process
import gleam/option.{None, Some}
import gleeunit/should
import helpers/fixtures
import helpers/portas_fake
import portas/telegram_porta.{NovosUpdates, TelegramPorta}
import portas/video_contexto_porta.{VideoContextoPorta}
import shell/arvore_supervisao
import shell/ator_vivo
import shell/receptor_telegram
import shell/sistema

@external(erlang, "gen_event", "start_link")
fn iniciar_gen_event() -> Result(process.Pid, Nil)

@external(erlang, "gen_event", "add_handler")
fn adicionar_handler_sinal(
  mgr: process.Pid,
  modulo: atom.Atom,
  alvo: process.Pid,
) -> atom.Atom

@external(erlang, "gen_event", "notify")
fn notificar_evento(mgr: process.Pid, sinal: atom.Atom) -> atom.Atom

@external(erlang, "gen_event", "stop")
fn parar_gen_event(mgr: process.Pid) -> atom.Atom

pub fn encerrar_arvore_para_poller_bloqueado_sem_reiniciar_test() {
  let iniciou_polling = process.new_subject()

  let api =
    TelegramPorta(
      obter_updates: fn(_) {
        process.send(iniciou_polling, True)
        // Simula long polling de 25s bloqueado aguardando resposta da API.
        process.sleep(60_000)
        NovosUpdates([])
      },
      baixar_arquivo: fn(_) { Ok(<<>>) },
      sinalizar: fn(_, _) { Ok(Nil) },
    )

  let vc_noop =
    VideoContextoPorta(
      obter: fn(_) { Ok(None) },
      salvar: fn(_) { Ok(Nil) },
      decrementar_perguntas: fn(_) { Ok(0) },
      remover: fn(_) { Ok(None) },
      limpar_expirados: fn(_) { Ok([]) },
    )

  let assert Ok(#(sup_pid, procs)) =
    arvore_supervisao.iniciar_aplicacao_com_controle(
      portas_fake.transacao_noop(),
      portas_fake.mensageiro_ok(),
      portas_fake.ponte_inacessivel(),
      vc_noop,
      fn(_) { Ok(Nil) },
      60_000,
      None,
      None,
      Some(fn(p: arvore_supervisao.ProcessosSupervisionados) {
        let portas = portas_fake.portas_ok(fixtures.config_padrao(), "ok")
        receptor_telegram.ConfigPoller(
          api: api,
          portas: portas,
          atrasadas: p.fila_atrasadas,
        )
      }),
      fn() { 0 },
      fn() { [] },
    )

  let assert Some(poller) = procs.poller_telegram

  // Aguarda o poller entrar no long polling bloqueante.
  process.receive(iniciou_polling, 2000) |> should.equal(Ok(True))
  ator_vivo.esta_vivo(poller) |> should.be_true

  // Encerramento gracioso deve finalizar o supervisor e o poller sem timeout
  // e sem disparar reinício do poller.
  sistema.encerrar_processo(sup_pid, 2000) |> should.be_ok
  process.is_alive(sup_pid) |> should.be_false
  ator_vivo.esta_vivo(poller) |> should.be_false
  process.receive(iniciou_polling, 150) |> should.be_error
}

pub fn encerrar_processo_ja_morto_retorna_ok_test() {
  let pid = process.spawn_unlinked(fn() { Nil })
  process.sleep(20)
  sistema.encerrar_processo(pid, 500) |> should.be_ok
}

pub fn amelie_sinal_notifica_sigterm_uma_unica_vez_e_ignora_sighup_test() {
  let assert Ok(mgr) = iniciar_gen_event()
  let _ =
    adicionar_handler_sinal(mgr, atom.create("amelie_sinal"), process.self())

  // SIGHUP não deve disparar encerramento.
  let _ = notificar_evento(mgr, atom.create("sighup"))
  // SIGTERM repetido deve notificar exatamente uma vez.
  let _ = notificar_evento(mgr, atom.create("sigterm"))
  let _ = notificar_evento(mgr, atom.create("sigterm"))

  sistema.aguardar_sinal_encerramento() |> should.equal("sigterm")
  let _ = parar_gen_event(mgr)
  Nil
}

pub fn instalar_tratador_sinais_nao_falha_no_boot_test() {
  sistema.instalar_tratador_sinais() |> should.equal(Nil)
}
