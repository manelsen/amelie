import adaptadores/gemini_http
import adaptadores/openrouter_http
import adaptadores/telegram_http
import adaptadores/transacao_sqlite
import adaptadores/whatsmeow_http
import dominio/erro
import dominio/id_chat
import dominio/transacao.{Descartada, Entregue, Falha, RespostaTexto}
import gleam/bytes_tree
import gleam/erlang/process.{type Subject}
import gleam/http/response
import gleam/int
import gleam/option.{None}
import gleam/otp/actor
import gleeunit/should
import helpers/portas_fake
import mist
import shell/cache_ia
import shell/disjuntor
import shell/entrega_auditada
import shell/fila_offline
import shell/ia_resiliente
import sqlight

type PedidoFila {
  RegistrarChamada(resposta: Subject(#(Int, String)))
}

fn iniciar_servidor_sequencial(
  respostas: List(#(Int, String)),
  contador_chamadas: Subject(Int),
) -> String {
  let assert Ok(started) =
    actor.new(respostas)
    |> actor.on_message(fn(restantes, msg) {
      let RegistrarChamada(resp) = msg
      case restantes {
        [primeira, ..cauda] -> {
          process.send(resp, primeira)
          actor.continue(cauda)
        }
        [] -> {
          process.send(resp, #(500, "{}"))
          actor.continue([])
        }
      }
    })
    |> actor.start

  let ator = started.data
  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(_req) {
      process.send(contador_chamadas, 1)
      let #(status, body) = process.call(ator, 1000, RegistrarChamada)
      response.new(status)
      |> response.set_header("content-type", "application/json")
      |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start

  let assert Ok(numero) = process.receive(porta, 2000)
  "http://127.0.0.1:" <> int.to_string(numero)
}

fn contar_chamadas(chamadas: Subject(Int), acc: Int) -> Int {
  case process.receive(chamadas, 0) {
    Ok(n) -> contar_chamadas(chamadas, acc + n)
    Error(Nil) -> acc
  }
}

fn esperar_status(
  conn: sqlight.Connection,
  chat_id: id_chat.IdChat,
  esperado: transacao.StatusTransacao,
  tentativas: Int,
) -> Nil {
  case transacao_sqlite.obter_por_chat(conn, chat_id) {
    Ok([tx, ..]) if tx.status == esperado -> Nil
    _ if tentativas > 0 -> {
      process.sleep(10)
      esperar_status(conn, chat_id, esperado, tentativas - 1)
    }
    _ -> panic as "timeout esperando status da transação"
  }
}

pub fn telegram_403_400_e_429_integracao_com_fila_offline_sqlite_test() {
  use conn <- sqlight.with_connection(":memory:")
  let transacoes = transacao_sqlite.criar(conn)
  let chamadas = process.new_subject()
  let base_url =
    iniciar_servidor_sequencial(
      [
        #(403, "{\"ok\":false,\"description\":\"Forbidden: bot was blocked\"}"),
        // 400 na rich message cai no HTML, que cai no texto puro; se
        // continuar 400, descarta.
        #(400, "{\"ok\":false,\"description\":\"Bad Request: chat not found\"}"),
        #(400, "{\"ok\":false,\"description\":\"Bad Request: chat not found\"}"),
        #(400, "{\"ok\":false,\"description\":\"Bad Request: chat not found\"}"),
        #(429, "{\"ok\":false,\"description\":\"Too Many Requests\"}"),
        #(200, "{\"ok\":true,\"result\":{\"message_id\":1}}"),
      ],
      chamadas,
    )
  let mensageiro = telegram_http.criar_com_base(base_url, "token-teste")

  // 403 -> descarta imediato como ErroComunicacao(EntregaRecusada, _)
  let tg_403 = id_chat.telegram(100)
  entrega_auditada.enviar(tg_403, RespostaTexto, "oi", mensageiro, transacoes)
  |> should.be_error
  let assert Ok([tx_403]) = transacao_sqlite.obter_por_chat(conn, tg_403)
  tx_403.status |> should.equal(Descartada)

  // 400 -> descarta imediato como ErroComunicacao(EntregaRecusada, _)
  let tg_400 = id_chat.telegram(101)
  entrega_auditada.enviar(tg_400, RespostaTexto, "oi", mensageiro, transacoes)
  |> should.be_error
  let assert Ok([tx_400]) = transacao_sqlite.obter_por_chat(conn, tg_400)
  tx_400.status |> should.equal(Descartada)

  // 429 -> fica para reenvio pela fila_offline quando servidor volta 200
  let tg_429 = id_chat.telegram(102)
  entrega_auditada.enviar(tg_429, RespostaTexto, "oi", mensageiro, transacoes)
  |> should.be_ok
  let assert Ok([tx_429]) = transacao_sqlite.obter_por_chat(conn, tg_429)
  tx_429.status |> should.equal(Falha)
  tx_429.tentativas |> should.equal(1)

  let assert Ok(fila) =
    fila_offline.iniciar(
      transacoes,
      mensageiro,
      portas_fake.ponte_inacessivel(),
      3,
    )
  fila_offline.disparar(fila)

  esperar_status(conn, tg_429, Entregue, 100)
  contar_chamadas(chamadas, 0) |> should.equal(6)
}

type MsgBridge {
  DefinirConectado(Bool)
  ConsultarHealth(Subject(Bool))
}

pub fn bridge_sessao_indisponivel_preserva_tentativas_ate_reconectar_test() {
  use conn <- sqlight.with_connection(":memory:")
  let transacoes = transacao_sqlite.criar(conn)

  let assert Ok(started) =
    actor.new(False)
    |> actor.on_message(fn(conectado, msg) {
      case msg {
        DefinirConectado(novo) -> actor.continue(novo)
        ConsultarHealth(resp) -> {
          process.send(resp, conectado)
          actor.continue(conectado)
        }
      }
    })
    |> actor.start
  let estado = started.data

  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      let conectado = process.call(estado, 1000, ConsultarHealth)
      let #(status, body) = case req.path, conectado {
        "/health", False -> #(200, "{\"connected\":false,\"logged_in\":false}")
        "/health", True -> #(200, "{\"connected\":true,\"logged_in\":true}")
        _, False -> #(
          503,
          "{\"code\":\"whatsapp_disconnected\",\"error\":\"websocket fechado\"}",
        )
        _, True -> #(200, "{\"ok\":true}")
      }
      response.new(status)
      |> response.set_header("content-type", "application/json")
      |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start
  let assert Ok(numero) = process.receive(porta, 2000)

  let conn_bridge =
    whatsmeow_http.Conexao(
      url: "http://127.0.0.1:" <> int.to_string(numero),
      token: "tok",
    )
  let mensageiro = whatsmeow_http.criar(conn_bridge)
  let ponte = whatsmeow_http.criar_ponte(conn_bridge)

  let assert Ok(chat_wa) = id_chat.whatsapp("5531999990000@s.whatsapp.net")
  entrega_auditada.enviar(chat_wa, RespostaTexto, "oi", mensageiro, transacoes)
  |> should.be_ok

  let assert Ok([tx_pendente]) = transacao_sqlite.obter_por_chat(conn, chat_wa)
  tx_pendente.status |> should.equal(Falha)
  // Erro de sessão indisponível não gasta tentativas.
  tx_pendente.tentativas |> should.equal(0)

  let assert Ok(fila) = fila_offline.iniciar(transacoes, mensageiro, ponte, 3)
  process.send(estado, DefinirConectado(True))
  fila_offline.disparar(fila)

  esperar_status(conn, chat_wa, Entregue, 100)
}

pub fn gemini_http_400_e_503_integracao_ia_resiliente_e_disjuntor_test() {
  let chamadas = process.new_subject()
  let url_base =
    iniciar_servidor_sequencial(
      [
        #(400, "{\"error\":\"bad request\"}"),
        #(503, "{\"error\":\"unavailable\"}"),
        #(503, "{\"error\":\"unavailable\"}"),
        #(503, "{\"error\":\"unavailable\"}"),
        #(503, "{\"error\":\"unavailable\"}"),
        #(503, "{\"error\":\"unavailable\"}"),
        #(503, "{\"error\":\"unavailable\"}"),
      ],
      chamadas,
    )
  let assert Ok(cb) =
    disjuntor.iniciar_com_config(disjuntor.Config(
      limite_falhas: 2,
      reset_ms: 60_000,
      timeout_sondagem_ms: 1000,
    ))
  let assert Ok(cache) = cache_ia.iniciar()
  let ia =
    ia_resiliente.envolver_com_espera(
      gemini_http.criar_com_prefixo("chave", url_base <> "/"),
      cb,
      cache,
      5,
    )

  // 400 não retenta e não conta falha no disjuntor.
  let assert Error(e_400) =
    ia.gerar_texto(None, "p1", [], "gemini-3.5-flash-lite")
  e_400 |> should.equal(erro.ia_status("Gemini", 400))
  contar_chamadas(chamadas, 0) |> should.equal(1)
  disjuntor.obter_estado(cb) |> should.equal(disjuntor.Fechado(0))

  // 1ª chamada 503: retenta 3 vezes e soma 1 falha ao disjuntor.
  let assert Error(e_503) =
    ia.gerar_texto(None, "p2", [], "gemini-3.5-flash-lite")
  e_503 |> should.equal(erro.ia_status("Gemini", 503))
  contar_chamadas(chamadas, 0) |> should.equal(3)
  disjuntor.obter_estado(cb) |> should.equal(disjuntor.Fechado(1))

  // 2ª chamada 503: retenta 3 vezes e abre o circuito.
  ia.gerar_texto(None, "p3", [], "gemini-3.5-flash-lite") |> should.be_error
  contar_chamadas(chamadas, 0) |> should.equal(3)
  disjuntor.pode_executar(cb) |> should.be_false

  // Circuito aberto bloqueia sem encostar no HTTP.
  let assert Error(e_aberto) =
    ia.gerar_texto(None, "p4", [], "gemini-3.5-flash-lite")
  e_aberto
  |> should.equal(erro.ia_servico("serviço de IA temporariamente indisponível"))
  contar_chamadas(chamadas, 0) |> should.equal(0)
}

pub fn openrouter_http_429_retenta_e_recupera_com_ia_resiliente_test() {
  let chamadas = process.new_subject()
  let url_base =
    iniciar_servidor_sequencial(
      [
        #(429, "{\"error\":\"rate limit\"}"),
        #(200, "{\"choices\":[{\"message\":{\"content\":\"resposta or ok\"}}]}"),
      ],
      chamadas,
    )
  let assert Ok(cb) = disjuntor.iniciar()
  let assert Ok(cache) = cache_ia.iniciar()
  let ia =
    ia_resiliente.envolver_com_espera(
      openrouter_http.criar_com_url("chave", url_base <> "/v1/chat/completions"),
      cb,
      cache,
      5,
    )

  ia.gerar_texto(None, "p1", [], "openai/gpt-4o")
  |> should.equal(Ok("resposta or ok"))
  contar_chamadas(chamadas, 0) |> should.equal(2)
  disjuntor.obter_estado(cb) |> should.equal(disjuntor.Fechado(0))
}
