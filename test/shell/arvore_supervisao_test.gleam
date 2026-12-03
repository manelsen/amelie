import core/metricas_resumo
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleeunit/should
import helpers/fixtures
import helpers/portas_fake
import portas/telegram_porta.{FalhaPolling, TelegramPorta}
import shell/arvore_supervisao
import shell/ator_vivo
import shell/cache_ia
import shell/disjuntor
import shell/fila_atrasadas
import shell/manutencao
import shell/metricas
import shell/receptor_telegram

pub fn arvore_supervisao_inicializacao_test() {
  let transacoes = portas_fake.transacao_noop()
  let mensageiro = portas_fake.mensageiro_ok()

  let assert Ok(#(_sup, procs)) =
    arvore_supervisao.iniciar(
      transacoes,
      mensageiro,
      portas_fake.ponte_inacessivel(),
    )

  // 1. Circuit breaker responde normalmente
  disjuntor.pode_executar(procs.cb_gemini) |> should.be_true
  disjuntor.pode_executar(procs.cb_openrouter) |> should.be_true

  // 2. Cache IA armazena e recupera
  cache_ia.guardar(procs.cache_gemini, "chave_teste", "valor_teste")
  cache_ia.obter(procs.cache_gemini, "chave_teste")
  |> should.equal(Some("valor_teste"))

  // 3. Métricas acumulam
  metricas.registrar(procs.metricas, metricas_resumo.MensagensProcessadas)
  let estado_metricas = metricas.consultar(procs.metricas)
  estado_metricas.mensagens |> should.equal(1)

  // 4. Manutenção supervisionada responde a comando sob demanda
  manutencao.executar_agora(procs.manutencao)
}

pub fn arvore_supervisao_recuperacao_apos_crash_test() {
  let transacoes = portas_fake.transacao_noop()
  let mensageiro = portas_fake.mensageiro_ok()

  let assert Ok(#(_sup, procs)) =
    arvore_supervisao.iniciar(
      transacoes,
      mensageiro,
      portas_fake.ponte_inacessivel(),
    )

  // Registra métrica inicial
  metricas.registrar(procs.metricas, metricas_resumo.MensagensProcessadas)
  { metricas.consultar(procs.metricas) }.mensagens |> should.equal(1)

  // Obtém o PID do processo atual
  let assert Ok(pid_antigo) = process.subject_owner(procs.metricas)

  // Simula um crash fatal no worker
  process.kill(pid_antigo)

  // Verifica que o supervisor OneForOne recriou o processo com um novo PID.
  // Espera ativa, não tempo fixo: numa máquina ocupada o reinício passa de
  // 100 ms e o teste falhava sem haver defeito.
  let assert Ok(pid_novo) = esperar_novo_dono(procs.metricas, pid_antigo, 200)
  { pid_antigo == pid_novo } |> should.be_false

  // O subject nomeado continua funcionando normalmente!
  metricas.registrar(procs.metricas, metricas_resumo.MensagensProcessadas)
  { metricas.consultar(procs.metricas) }.mensagens |> should.equal(1)
}

pub fn arvore_supervisao_isolamento_de_falhas_test() {
  let transacoes = portas_fake.transacao_noop()
  let mensageiro = portas_fake.mensageiro_ok()

  let assert Ok(#(_sup, procs)) =
    arvore_supervisao.iniciar(
      transacoes,
      mensageiro,
      portas_fake.ponte_inacessivel(),
    )

  // Salva dado no cache
  cache_ia.guardar(procs.cache_gemini, "teste_isolamento", "dado_protegido")

  // Mata o circuit breaker
  let assert Ok(pid_cb) = process.subject_owner(procs.cb_gemini)
  process.kill(pid_cb)

  // Espera o supervisor recriar o disjuntor (ver `esperar_novo_dono`).
  let assert Ok(_) = esperar_novo_dono(procs.cb_gemini, pid_cb, 200)

  // O cache permaneceu intacto e o dado ainda existe
  cache_ia.obter(procs.cache_gemini, "teste_isolamento")
  |> should.equal(Some("dado_protegido"))

  // E o circuit breaker foi reiniciado
  disjuntor.pode_executar(procs.cb_gemini) |> should.be_true
}

/// Até `tentativas` × 10 ms pelo dono do subject nomeado, diferente de `antigo`.
fn esperar_novo_dono(
  subject: process.Subject(m),
  antigo: process.Pid,
  tentativas: Int,
) -> Result(process.Pid, Nil) {
  case process.subject_owner(subject) {
    Ok(pid) if pid != antigo -> Ok(pid)
    _ if tentativas <= 0 -> Error(Nil)
    _ -> {
      process.sleep(10)
      esperar_novo_dono(subject, antigo, tentativas - 1)
    }
  }
}

pub fn concorrencia_com_quedas_dos_atores_nao_gera_panic_test() {
  let assert Ok(#(_sup, procs)) =
    arvore_supervisao.iniciar(
      portas_fake.transacao_noop(),
      portas_fake.mensageiro_ok(),
      portas_fake.ponte_inacessivel(),
    )

  let concluidos = process.new_subject()
  list.repeat(Nil, 8)
  |> list.each(fn(_) {
    process.spawn(fn() {
      list.repeat(Nil, 40)
      |> list.each(fn(_) {
        let _ = disjuntor.pode_executar(procs.cb_gemini)
        disjuntor.registrar_sucesso(procs.cb_gemini)
        cache_ia.guardar(procs.cache_gemini, "k", "v")
        let _ = cache_ia.obter(procs.cache_gemini, "k")
        metricas.registrar(procs.metricas, metricas_resumo.MensagensProcessadas)
        let _ = metricas.consultar(procs.metricas)
        fila_atrasadas.enfileirar(procs.fila_atrasadas, fn() { Nil })
        process.sleep(1)
      })
      process.send(concluidos, Nil)
    })
  })

  // Derruba cada ator supervisionado enquanto os clientes estão ativos
  // (4 reinícios no total, dentro da tolerância 5 em 10 s).
  process.sleep(5)
  matar_se_vivo(procs.cb_gemini)
  process.sleep(5)
  matar_se_vivo(procs.cache_gemini)
  process.sleep(5)
  matar_se_vivo(procs.metricas)
  process.sleep(5)
  matar_se_vivo(procs.fila_atrasadas)

  list.repeat(Nil, 8)
  |> list.each(fn(_) {
    let assert Ok(Nil) = process.receive(concluidos, 5000)
  })

  process.sleep(50)
  ator_vivo.esta_vivo(procs.cb_gemini) |> should.be_true
  ator_vivo.esta_vivo(procs.cache_gemini) |> should.be_true
  ator_vivo.esta_vivo(procs.metricas) |> should.be_true
  ator_vivo.esta_vivo(procs.fila_atrasadas) |> should.be_true
}

fn matar_se_vivo(subject: process.Subject(m)) -> Nil {
  case process.subject_owner(subject) {
    Ok(pid) -> process.kill(pid)
    Error(Nil) -> Nil
  }
}

pub fn iniciar_aplicacao_reinicia_poller_telegram_apos_crash_test() {
  let chamadas = process.new_subject()
  let telegram_api =
    TelegramPorta(
      obter_updates: fn(offset) {
        process.send(chamadas, offset)
        FalhaPolling(aviso: None, esperar_ms: 25)
      },
      sinalizar: fn(_, _) { Ok(Nil) },
      baixar_arquivo: fn(_) { Ok(<<>>) },
    )

  let assert Ok(#(_sup, procs)) =
    arvore_supervisao.iniciar_aplicacao(
      portas_fake.transacao_noop(),
      portas_fake.mensageiro_ok(),
      portas_fake.ponte_inacessivel(),
      portas_fake.video_contexto_noop(),
      fn(_) { Ok(Nil) },
      60_000,
      None,
      None,
      Some(fn(supervisionados: arvore_supervisao.ProcessosSupervisionados) {
        receptor_telegram.ConfigPoller(
          api: telegram_api,
          portas: portas_fake.portas_ok(fixtures.config_padrao(), "ok"),
          atrasadas: supervisionados.fila_atrasadas,
        )
      }),
    )

  let assert Some(poller) = procs.poller_telegram
  let assert Ok(_) = process.receive(chamadas, 2000)
  let assert Ok(pid_antigo) = process.subject_owner(poller)

  process.kill(pid_antigo)

  let assert Ok(pid_novo) = esperar_novo_dono(poller, pid_antigo, 200)
  { pid_antigo == pid_novo } |> should.be_false

  drenar_chamadas(chamadas)
  let assert Ok(_) = process.receive(chamadas, 2000)
  Nil
}

fn drenar_chamadas(chamadas: process.Subject(Int)) -> Nil {
  case process.receive(chamadas, 0) {
    Ok(_) -> drenar_chamadas(chamadas)
    Error(Nil) -> Nil
  }
}
