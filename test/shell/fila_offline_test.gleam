// Testes do ciclo de retry da fila offline.

import dominio/erro
import dominio/transacao as t
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/actor
import gleeunit/should
import helpers/fixtures
import helpers/portas_fake
import portas/mensageiro_porta.{MensageiroPorta}
import portas/ponte_porta.{PontePorta, StatusPonte}
import portas/transacao_porta.{type TransacaoPorta, TransacaoPorta}
import shell/fila_offline
import shell/sistema

fn ponte_ok() {
  portas_fake.ponte_com_status(StatusPonte(
    conectado: True,
    logado: True,
    telefone: None,
  ))
}

fn ponte_deslogada() {
  portas_fake.ponte_com_status(StatusPonte(
    conectado: True,
    logado: False,
    telefone: None,
  ))
}

fn tx_pendente(id: Int, tentativas: Int) -> t.Transacao {
  t.Transacao(
    id: Some(id),
    chat_id: fixtures.id("chat1@c.us"),
    remetente: "amelie",
    tipo: "texto",
    conteudo: "mensagem pendente",
    status: t.Falha,
    criado_em: 0,
    atualizado_em: None,
    tentativas: tentativas,
    erro: None,
  )
}

// ---------------------------------------------------------------------------
// Retry com sucesso
// ---------------------------------------------------------------------------

pub fn retry_sucesso_marca_entregue_test() {
  let ref_entregue = process.new_subject()
  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      obter_pendentes: fn() { Ok([tx_pendente(99, 1)]) },
      marcar_entregue: fn(id) {
        process.send(ref_entregue, id)
        Ok(Nil)
      },
    )
  let mensageiro =
    MensageiroPorta(
      enviar: fn(_, _) { Ok(Nil) },
      enviar_citando: fn(_, _, _, _) { Ok(Nil) },
      reagir: fn(_, _, _, _) { Ok(Nil) },
    )

  let assert Ok(fila) =
    fila_offline.iniciar(transacoes, mensageiro, ponte_ok(), 3)
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  let assert Ok(id) = process.receive(ref_entregue, 100)
  id |> should.equal(99)
}

// ---------------------------------------------------------------------------
// Retry com falha
// ---------------------------------------------------------------------------

pub fn retry_falha_atualiza_tentativas_test() {
  let ref_erro = process.new_subject()
  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      atualizar_erro: fn(id, _msg, tentativas) {
        process.send(ref_erro, #(id, tentativas))
        Ok(Nil)
      },
      obter_pendentes: fn() { Ok([tx_pendente(5, 1)]) },
    )
  let mensageiro =
    MensageiroPorta(
      enviar: fn(_, _) { Error(erro.comunicacao("offline")) },
      enviar_citando: fn(_, _, _, _) { Error(erro.comunicacao("offline")) },
      reagir: fn(_, _, _, _) { Ok(Nil) },
    )

  let assert Ok(fila) =
    fila_offline.iniciar(transacoes, mensageiro, ponte_ok(), 3)
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  let assert Ok(#(id, tentativas)) = process.receive(ref_erro, 100)
  id |> should.equal(5)
  tentativas |> should.equal(2)
}

// ---------------------------------------------------------------------------
// Descarte após máximo de tentativas
// ---------------------------------------------------------------------------

pub fn retry_descarta_apos_max_tentativas_test() {
  let ref_status = process.new_subject()
  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      atualizar_status: fn(id, status) {
        process.send(ref_status, #(id, status))
        Ok(Nil)
      },
      obter_pendentes: fn() { Ok([tx_pendente(3, 3)]) },
    )
  let mensageiro =
    MensageiroPorta(
      enviar: fn(_, _) { Error(erro.comunicacao("offline")) },
      enviar_citando: fn(_, _, _, _) { Error(erro.comunicacao("offline")) },
      reagir: fn(_, _, _, _) { Ok(Nil) },
    )

  let assert Ok(fila) =
    fila_offline.iniciar(transacoes, mensageiro, ponte_ok(), 3)
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  let assert Ok(#(id, status)) = process.receive(ref_status, 100)
  id |> should.equal(3)
  status |> should.equal(t.Descartada)
}

// ---------------------------------------------------------------------------
// Sem pendentes
// ---------------------------------------------------------------------------

pub fn sem_pendentes_nao_envia_test() {
  let ref_enviou = process.new_subject()
  let transacoes = portas_fake.transacao_noop()
  let mensageiro =
    MensageiroPorta(
      enviar: fn(_, _) {
        process.send(ref_enviou, True)
        Ok(Nil)
      },
      enviar_citando: fn(_, _, _, _) { Ok(Nil) },
      reagir: fn(_, _, _, _) { Ok(Nil) },
    )

  let assert Ok(fila) =
    fila_offline.iniciar(transacoes, mensageiro, ponte_ok(), 3)
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  process.receive(ref_enviou, 50) |> should.be_error
}

// ---------------------------------------------------------------------------
// Transação sem id é ignorada
// ---------------------------------------------------------------------------

pub fn tx_sem_id_e_ignorada_test() {
  let ref_enviou = process.new_subject()
  let tx_sem_id =
    t.Transacao(
      id: None,
      chat_id: fixtures.id("chat1@c.us"),
      remetente: "amelie",
      tipo: "texto",
      conteudo: "órfã",
      status: t.Falha,
      criado_em: 0,
      atualizado_em: None,
      tentativas: 0,
      erro: None,
    )
  let transacoes =
    TransacaoPorta(..portas_fake.transacao_noop(), obter_pendentes: fn() {
      Ok([tx_sem_id])
    })
  let mensageiro =
    MensageiroPorta(
      enviar: fn(_, _) {
        process.send(ref_enviou, True)
        Ok(Nil)
      },
      enviar_citando: fn(_, _, _, _) { Ok(Nil) },
      reagir: fn(_, _, _, _) { Ok(Nil) },
    )

  let assert Ok(fila) =
    fila_offline.iniciar(transacoes, mensageiro, ponte_ok(), 3)
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  process.receive(ref_enviou, 50) |> should.be_error
}

// ---------------------------------------------------------------------------
// Classificação de erro definitivo e descarte imediato
// ---------------------------------------------------------------------------

pub fn classificacao_erro_definitivo_test() {
  // Transitórios (não definitivos)
  fila_offline.e_erro_definitivo(erro.comunicacao("offline"))
  |> should.be_false
  fila_offline.e_erro_definitivo(erro.ErroTimeout("chamada http"))
  |> should.be_false
  fila_offline.e_erro_definitivo(erro.ErroBancoDados("locked"))
  |> should.be_false
  fila_offline.e_erro_definitivo(erro.ia_transitoria("503 indisponível"))
  |> should.be_false

  // Definitivos (devem ser descartados)
  fila_offline.e_erro_definitivo(erro.ErroValidacao("campo", "invalido"))
  |> should.be_true
  fila_offline.e_erro_definitivo(erro.ErroNaoAutorizado)
  |> should.be_true
  fila_offline.e_erro_definitivo(erro.entrega_recusada(
    "whatsmeow retornou status 400 [invalid_chat_id]",
  ))
  |> should.be_true
  fila_offline.e_erro_definitivo(erro.entrega_recusada(
    "Telegram: 403 Forbidden: bot was blocked by the user",
  ))
  |> should.be_true
}

pub fn retry_descarta_imediatamente_em_erro_definitivo_test() {
  let ref_status = process.new_subject()
  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      atualizar_status: fn(id, status) {
        process.send(ref_status, #(id, status))
        Ok(Nil)
      },
      obter_pendentes: fn() { Ok([tx_pendente(7, 1)]) },
    )
  let mensageiro =
    MensageiroPorta(
      enviar: fn(_, _) {
        Error(erro.entrega_recusada(
          "whatsmeow: [invalid_chat_id] destinatario inexistente",
        ))
      },
      enviar_citando: fn(_, _, _, _) {
        Error(erro.entrega_recusada("whatsmeow: [invalid_chat_id]"))
      },
      reagir: fn(_, _, _, _) { Ok(Nil) },
    )

  // tentativas_max é 5, mas deve descartar NA PRIMEIRA tentativa pois o erro é definitivo!
  let assert Ok(fila) =
    fila_offline.iniciar(transacoes, mensageiro, ponte_ok(), 5)
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  let assert Ok(#(id, status)) = process.receive(ref_status, 100)
  id |> should.equal(7)
  status |> should.equal(t.Descartada)
}

// ---------------------------------------------------------------------------
// Sessão do WhatsApp fora do ar
// ---------------------------------------------------------------------------

const erro_logout =
  "whatsmeow retornou status 503 [whatsapp_logged_out]: sessão removida pelo WhatsApp"

pub fn classificacao_erro_sessao_test() {
  fila_offline.e_erro_sessao(erro.sessao_whatsapp(erro_logout))
  |> should.be_true
  fila_offline.e_erro_sessao(erro.sessao_whatsapp(
    "whatsmeow retornou status 503 [whatsapp_disconnected]: websocket fechado",
  ))
  |> should.be_true
  fila_offline.e_erro_sessao(erro.entrega_recusada(
    "whatsmeow retornou status 400 [invalid_chat_id]",
  ))
  |> should.be_false
  fila_offline.e_erro_sessao(erro.ErroTimeout("[whatsapp_disconnected]"))
  |> should.be_false

  // Sessão fora do ar não é motivo para descartar a resposta.
  fila_offline.e_erro_definitivo(erro.sessao_whatsapp(erro_logout))
  |> should.be_false
}

type Evento {
  Enviou
  AtualizouErro(id: Int, tentativas: Int)
  AtualizouStatus(id: Int, status: t.StatusTransacao)
}

fn transacoes_capturar(
  ref: process.Subject(Evento),
  pendentes: List(t.Transacao),
) -> TransacaoPorta {
  TransacaoPorta(
    ..portas_fake.transacao_noop(),
    atualizar_status: fn(id, status) {
      process.send(ref, AtualizouStatus(id, status))
      Ok(Nil)
    },
    atualizar_erro: fn(id, _, tentativas) {
      process.send(ref, AtualizouErro(id, tentativas))
      Ok(Nil)
    },
    obter_pendentes: fn() { Ok(pendentes) },
  )
}

fn mensageiro_capturar(
  ref: process.Subject(Evento),
  resultado: Result(Nil, erro.Erro),
) {
  MensageiroPorta(
    enviar: fn(_, _) {
      process.send(ref, Enviou)
      resultado
    },
    enviar_citando: fn(_, _, _, _) { resultado },
    reagir: fn(_, _, _, _) { Ok(Nil) },
  )
}

fn processar(
  pendentes: List(t.Transacao),
  ponte,
  envio: Result(Nil, erro.Erro),
) -> List(Evento) {
  let ref = process.new_subject()
  let assert Ok(fila) =
    fila_offline.iniciar(
      transacoes_capturar(ref, pendentes),
      mensageiro_capturar(ref, envio),
      ponte,
      3,
    )
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)
  coletar(ref, [])
}

fn coletar(ref: process.Subject(Evento), acc: List(Evento)) -> List(Evento) {
  case process.receive(ref, 20) {
    Ok(evento) -> coletar(ref, [evento, ..acc])
    Error(_) -> list.reverse(acc)
  }
}

pub fn sessao_fora_do_ar_nao_envia_nem_gasta_tentativa_test() {
  let tx = t.Transacao(..tx_pendente(11, 2), criado_em: sistema.agora_s())

  processar([tx], ponte_deslogada(), Ok(Nil))
  |> should.equal([])
}

pub fn ponte_inacessivel_tambem_aguarda_test() {
  let tx = t.Transacao(..tx_pendente(12, 0), criado_em: sistema.agora_s())

  processar([tx], portas_fake.ponte_inacessivel(), Ok(Nil))
  |> should.equal([])
}

pub fn sessao_fora_do_ar_alem_do_prazo_descarta_test() {
  let criado_em = sistema.agora_s() - fila_offline.prazo_espera_sessao_s - 60
  let tx = t.Transacao(..tx_pendente(13, 1), criado_em: criado_em)

  processar([tx], ponte_deslogada(), Ok(Nil))
  |> should.equal([AtualizouErro(13, 1), AtualizouStatus(13, t.Descartada)])
}

pub fn sessao_fora_do_ar_nao_segura_telegram_test() {
  let tx =
    t.Transacao(
      ..tx_pendente(14, 0),
      chat_id: fixtures.id("tg:123"),
      criado_em: sistema.agora_s(),
    )

  processar([tx], ponte_deslogada(), Ok(Nil))
  |> should.equal([Enviou])
}

pub fn erro_de_sessao_no_reenvio_nao_gasta_tentativa_test() {
  // A ponte disse que estava de pé, mas a sessão caiu antes do envio.
  processar(
    [tx_pendente(15, 2)],
    ponte_ok(),
    Error(erro.sessao_whatsapp(erro_logout)),
  )
  |> should.equal([Enviou, AtualizouErro(15, 2)])
}

pub fn falha_trava_o_chat_no_ciclo_mas_nao_os_outros_test() {
  // Duas partes de uma resposta e uma transação de outro chat. A primeira
  // parte falha: a segunda não pode sair antes dela; o outro chat segue.
  let parte1 = tx_pendente(21, 0)
  let parte2 = tx_pendente(22, 0)
  let outro = t.Transacao(..tx_pendente(23, 0), chat_id: fixtures.id("tg:999"))

  processar(
    [parte1, parte2, outro],
    ponte_ok(),
    Error(erro.comunicacao("telegram status 502")),
  )
  |> should.equal([Enviou, AtualizouErro(21, 1), Enviou, AtualizouErro(23, 1)])
}

pub fn sessao_fora_ve_o_prazo_de_todas_as_do_chat_test() {
  // Com a sessão fora nada sai do chat, então a ordem não trava o ciclo:
  // as duas vencidas são descartadas agora, não só a primeira.
  let vencida = sistema.agora_s() - fila_offline.prazo_espera_sessao_s - 60
  let a = t.Transacao(..tx_pendente(31, 0), criado_em: vencida)
  let b = t.Transacao(..tx_pendente(32, 0), criado_em: vencida)

  processar([a, b], ponte_deslogada(), Ok(Nil))
  |> should.equal([
    AtualizouErro(31, 0),
    AtualizouStatus(31, t.Descartada),
    AtualizouErro(32, 0),
    AtualizouStatus(32, t.Descartada),
  ])
}

// ---------------------------------------------------------------------------
// Agendamento periódico interno
// ---------------------------------------------------------------------------

pub fn ator_periodico_dispara_ciclos_sozinho_test() {
  let ref_entregue = process.new_subject()
  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      obter_pendentes: fn() { Ok([tx_pendente(42, 0)]) },
      marcar_entregue: fn(id) {
        process.send(ref_entregue, id)
        Ok(Nil)
      },
    )
  let mensageiro =
    MensageiroPorta(
      enviar: fn(_, _) { Ok(Nil) },
      enviar_citando: fn(_, _, _, _) { Ok(Nil) },
      reagir: fn(_, _, _, _) { Ok(Nil) },
    )
  let nome = process.new_name("fila_offline_periodica")
  let assert Ok(iniciado) =
    fila_offline.iniciar_actor_periodico(
      transacoes,
      mensageiro,
      ponte_ok(),
      3,
      Some(10),
      Some(nome),
    )

  // O primeiro Tick dispara após 10ms sem enviar nada manualmente.
  process.receive(ref_entregue, 1000) |> should.equal(Ok(42))
  process.unlink(iniciado.pid)
  process.kill(iniciado.pid)
  let _ = process.unregister(nome)
  Nil
}

pub fn troca_de_chip_descarta_pendentes_do_chip_anterior_test() {
  let descartadas = process.new_subject()
  let enviadas = process.new_subject()
  let tx_chip_antigo =
    t.Transacao(
      ..t.novo(fixtures.chat_id(), t.RespostaTexto, "oi"),
      id: Some(77),
      remetente: "5511999990001",
    )
  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      obter_pendentes: fn() { Ok([tx_chip_antigo]) },
      atualizar_status: fn(id, status) {
        case status {
          t.Descartada -> process.send(descartadas, id)
          _ -> Nil
        }
        Ok(Nil)
      },
    )
  let mensageiro =
    MensageiroPorta(..portas_fake.mensageiro_ok(), enviar: fn(cid, _) {
      process.send(enviadas, cid)
      Ok(Nil)
    })
  let ponte_novo_chip =
    portas_fake.ponte_com_status(StatusPonte(
      conectado: True,
      logado: True,
      telefone: Some("5511999990002"),
    ))

  let assert Ok(fila) =
    fila_offline.iniciar(transacoes, mensageiro, ponte_novo_chip, 3)
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  process.receive(descartadas, 1000) |> should.equal(Ok(77))
  process.receive(enviadas, 100) |> should.be_error
}

pub fn mesmo_telefone_normaliza_formato_e_nono_digito_br_test() {
  fila_offline.mesmo_telefone("+55 (31) 99999-0001", "553199990001")
  |> should.be_true
  fila_offline.mesmo_telefone("5531999990001", "553199990001")
  |> should.be_true
  fila_offline.mesmo_telefone("553133334444", "5531933334444")
  |> should.be_false
  fila_offline.mesmo_telefone("5511999990001", "5511999990002")
  |> should.be_false
  fila_offline.mesmo_telefone("", "")
  |> should.be_false
}

pub fn mesmo_chip_com_formatacao_diferente_nao_descarta_pendente_test() {
  let descartadas = process.new_subject()
  let enviadas = process.new_subject()
  let tx =
    t.Transacao(
      ..t.novo(fixtures.chat_id(), t.RespostaTexto, "oi"),
      id: Some(88),
      remetente: "+55 (31) 99999-0001",
    )
  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      obter_pendentes: fn() { Ok([tx]) },
      atualizar_status: fn(id, status) {
        case status {
          t.Descartada -> process.send(descartadas, id)
          _ -> Nil
        }
        Ok(Nil)
      },
    )
  let mensageiro =
    MensageiroPorta(..portas_fake.mensageiro_ok(), enviar: fn(cid, _) {
      process.send(enviadas, cid)
      Ok(Nil)
    })
  let ponte =
    portas_fake.ponte_com_status(StatusPonte(
      conectado: True,
      logado: True,
      telefone: Some("553199990001"),
    ))

  let assert Ok(fila) = fila_offline.iniciar(transacoes, mensageiro, ponte, 3)
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  process.receive(enviadas, 1000) |> should.equal(Ok(fixtures.chat_id()))
  process.receive(descartadas, 100) |> should.be_error
}

fn fila_de_itens(itens: List(a), padrao: a) -> fn() -> a {
  let assert Ok(iniciado) =
    actor.new(itens)
    |> actor.on_message(fn(estado, reply: process.Subject(a)) {
      case estado {
        [primeiro, ..resto] -> {
          process.send(reply, primeiro)
          actor.continue(resto)
        }
        [] -> {
          process.send(reply, padrao)
          actor.continue([])
        }
      }
    })
    |> actor.start
  fn() { process.call(iniciado.data, 1000, fn(reply) { reply }) }
}

pub fn troca_de_chip_preserva_pendente_do_chip_novo_e_descarta_antigo_e_legado_test() {
  let descartadas = process.new_subject()
  let enviadas = process.new_subject()

  let chat_antigo = fixtures.id("5511900000001@s.whatsapp.net")
  let chat_legado = fixtures.id("5511900000002@s.whatsapp.net")
  let chat_novo = fixtures.id("5511900000003@s.whatsapp.net")

  let tx_ciclo1 =
    t.Transacao(
      ..t.novo(chat_antigo, t.RespostaTexto, "antes da troca"),
      id: Some(100),
      remetente: "5511999990001",
    )
  let tx_antigo =
    t.Transacao(
      ..t.novo(chat_antigo, t.RespostaTexto, "chip antigo"),
      id: Some(101),
      remetente: "5511999990001",
    )
  let tx_legado =
    t.Transacao(
      ..t.novo(chat_legado, t.RespostaTexto, "legado"),
      id: Some(102),
      remetente: "bot",
    )
  let tx_novo =
    t.Transacao(
      ..t.novo(chat_novo, t.RespostaTexto, "chip novo"),
      id: Some(103),
      remetente: "+55 11 99999-0002",
    )

  let proximo_pendentes =
    fila_de_itens([[tx_ciclo1], [tx_antigo, tx_legado, tx_novo]], [])
  let proximo_status =
    fila_de_itens(
      [
        StatusPonte(
          conectado: True,
          logado: True,
          telefone: Some("5511999990001"),
        ),
        StatusPonte(
          conectado: True,
          logado: True,
          telefone: Some("5511999990002"),
        ),
      ],
      StatusPonte(conectado: True, logado: True, telefone: None),
    )

  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      obter_pendentes: fn() { Ok(proximo_pendentes()) },
      atualizar_status: fn(id, status) {
        case status {
          t.Descartada -> process.send(descartadas, id)
          _ -> Nil
        }
        Ok(Nil)
      },
    )
  let mensageiro =
    MensageiroPorta(..portas_fake.mensageiro_ok(), enviar: fn(cid, _) {
      process.send(enviadas, cid)
      Ok(Nil)
    })
  let ponte =
    PontePorta(..ponte_ok(), checar_status: fn() { Ok(proximo_status()) })

  let assert Ok(fila) = fila_offline.iniciar(transacoes, mensageiro, ponte, 3)

  // Ciclo 1: registra ultimo_telefone = 5511999990001 e entrega tx_ciclo1.
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)
  process.receive(enviadas, 1000) |> should.equal(Ok(chat_antigo))

  // Ciclo 2: chip trocou para 5511999990002; descarta 101 e 102, mas entrega 103.
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  process.receive(descartadas, 1000) |> should.equal(Ok(101))
  process.receive(descartadas, 1000) |> should.equal(Ok(102))
  process.receive(descartadas, 100) |> should.be_error
  process.receive(enviadas, 1000) |> should.equal(Ok(chat_novo))
  process.receive(enviadas, 100) |> should.be_error
  sistema.limpar_telefone_sessao()
}

pub fn troca_de_chip_apos_queda_sem_pendentes_previos_descarta_backlog_test() {
  sistema.limpar_telefone_sessao()
  let descartadas = process.new_subject()
  let enviadas = process.new_subject()

  let chat_outage = fixtures.id("5511900000010@s.whatsapp.net")
  let chat_novo = fixtures.id("5511900000011@s.whatsapp.net")

  let tx_outage =
    t.Transacao(
      ..t.novo(chat_outage, t.RespostaTexto, "gerada na queda"),
      id: Some(201),
      remetente: "amelie",
      criado_em: sistema.agora_s(),
    )
  let tx_novo =
    t.Transacao(
      ..t.novo(chat_novo, t.RespostaTexto, "chip novo"),
      id: Some(202),
      remetente: "5511999990002",
      criado_em: sistema.agora_s(),
    )

  let proximo_pendentes =
    fila_de_itens([[], [tx_outage], [tx_outage, tx_novo]], [])
  let proximo_status =
    fila_de_itens(
      [
        StatusPonte(
          conectado: True,
          logado: True,
          telefone: Some("5511999990001"),
        ),
        StatusPonte(conectado: False, logado: False, telefone: None),
        StatusPonte(
          conectado: True,
          logado: True,
          telefone: Some("5511999990002"),
        ),
      ],
      StatusPonte(conectado: True, logado: True, telefone: None),
    )

  let transacoes =
    TransacaoPorta(
      ..portas_fake.transacao_noop(),
      obter_pendentes: fn() { Ok(proximo_pendentes()) },
      atualizar_status: fn(id, status) {
        case status {
          t.Descartada -> process.send(descartadas, id)
          _ -> Nil
        }
        Ok(Nil)
      },
    )
  let mensageiro =
    MensageiroPorta(..portas_fake.mensageiro_ok(), enviar: fn(cid, _) {
      process.send(enviadas, cid)
      Ok(Nil)
    })
  let ponte =
    PontePorta(..ponte_ok(), checar_status: fn() { Ok(proximo_status()) })

  let assert Ok(fila) = fila_offline.iniciar(transacoes, mensageiro, ponte, 3)

  // Ciclo 1: sem pendentes, mas inicializa ultimo_telefone = 5511999990001.
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)

  // Ciclo 2: sessão caída, tx_outage aguarda sem apagar ultimo_telefone.
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)
  process.receive(enviadas, 100) |> should.be_error
  process.receive(descartadas, 100) |> should.be_error

  // Ciclo 3: chip trocou para 5511999990002; descarta 201 e entrega 202.
  fila_offline.disparar(fila)
  fila_offline.sincronizar(fila)
  process.receive(descartadas, 1000) |> should.equal(Ok(201))
  process.receive(descartadas, 100) |> should.be_error
  process.receive(enviadas, 1000) |> should.equal(Ok(chat_novo))
  process.receive(enviadas, 100) |> should.be_error
  sistema.limpar_telefone_sessao()
}
