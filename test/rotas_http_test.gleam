//// Testes de integração HTTP exercitando o roteador real em `amelie.tratar_requisicao`
//// sobre um servidor Mist ativo, com SQLite em memória, atores reais e ponte falsa.

import adaptadores/armazenamento_sqlite
import adaptadores/config_sqlite
import adaptadores/historico_sqlite
import adaptadores/roteador_mensageiro
import adaptadores/telegram_http
import adaptadores/transacao_sqlite
import adaptadores/usuario_sqlite
import adaptadores/whatsmeow_http
import amelie
import dominio/id_chat
import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process.{type Subject}
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/httpc
import gleam/int
import gleam/option.{Some}
import gleam/string
import gleeunit/should
import helpers/portas_fake
import mist
import portas/config_porta.{type ConfigPorta}
import portas/mensageiro_porta.{MensageiroPorta}
import portas/ponte_porta
import shell/fila_atrasadas
import shell/fila_midia
import shell/metricas
import shell/sistema
import shell/tratador/base.{Portas}
import sqlight

const bridge_token = "token-secreto-da-ponte-para-rotas-http-test"

const tg_secret = "segredo-telegram-rotas"

const admin_tg_id = 777_888

const wa_chat = "5531999990000@s.whatsapp.net"

type Envios {
  Envios(whatsapp: Subject(String), telegram_admin: Subject(String))
}

fn iniciar_ponte_falsa(envios_wa: Subject(String)) -> String {
  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      case req.path {
        "/health" -> responder(200, "{\"connected\":true,\"logged_in\":true}")
        "/send" -> {
          let assert Ok(lido) = mist.read_body(req, 1024 * 1024)
          let assert Ok(corpo) = bit_array.to_string(lido.body)
          process.send(envios_wa, corpo)
          responder(200, "{\"ok\":true}")
        }
        _ -> responder(200, "{\"ok\":true}")
      }
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start
  let assert Ok(numero) = process.receive(porta, 2000)
  "http://127.0.0.1:" <> int.to_string(numero)
}

fn responder(
  status: Int,
  corpo: String,
) -> response.Response(mist.ResponseData) {
  response.new(status)
  |> response.set_header("content-type", "application/json")
  |> response.set_body(mist.Bytes(bytes_tree.from_string(corpo)))
}

fn iniciar_servidor_amelie(
  conn: sqlight.Connection,
) -> #(String, Envios, ConfigPorta) {
  let envios_wa = process.new_subject()
  let envios_tg = process.new_subject()
  let url_ponte = iniciar_ponte_falsa(envios_wa)

  let conexao = whatsmeow_http.Conexao(url: url_ponte, token: bridge_token)
  let wa_mensageiro = whatsmeow_http.criar(conexao)
  let tg_mensageiro =
    MensageiroPorta(
      enviar: fn(para, texto) {
        process.send(envios_tg, id_chat.para_texto(para) <> ":" <> texto)
        Ok(Nil)
      },
      enviar_citando: fn(para, _, _, texto) {
        process.send(envios_tg, id_chat.para_texto(para) <> ":" <> texto)
        Ok(Nil)
      },
      reagir: fn(_, _, _, _) { Ok(Nil) },
    )
  let mensageiro = roteador_mensageiro.criar(wa_mensageiro, tg_mensageiro)

  let assert Ok(fila) = fila_midia.iniciar_todas()
  let assert Ok(met) = metricas.iniciar()
  let assert Ok(atrasadas) = fila_atrasadas.iniciar()
  let config_p = config_sqlite.criar(conn)

  let portas =
    Portas(
      mensageiro: mensageiro,
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: config_p,
      historico: historico_sqlite.criar(conn),
      fila: fila,
      prompts: portas_fake.prompt_noop(),
      metricas: met,
      usuarios: usuario_sqlite.criar(conn),
      grupos: portas_fake.grupo_noop(),
      transacoes: transacao_sqlite.criar(conn),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: portas_fake.anti_spam_ok(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: whatsmeow_http.criar_ponte(conexao),
    )

  let rotas =
    amelie.criar_rotas(
      portas: portas,
      atrasadas: atrasadas,
      armazenamento: armazenamento_sqlite.criar(conn),
      telegram_secret: tg_secret,
      telegram_api: telegram_http.criar_api_com_base(url_ponte, "tok"),
      telegram_ativo: True,
      admin_avisos: Some(id_chat.telegram(admin_tg_id)),
      bridge_token: bridge_token,
    )

  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) { amelie.tratar_requisicao(req, rotas) })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start
  let assert Ok(numero) = process.receive(porta, 2000)

  #(
    "http://127.0.0.1:" <> int.to_string(numero),
    Envios(whatsapp: envios_wa, telegram_admin: envios_tg),
    config_p,
  )
}

fn requisitar(
  metodo: http.Method,
  url: String,
  cabecalhos: List(#(String, String)),
  body: String,
) -> response.Response(String) {
  let assert Ok(req) = request.to(url)
  let req =
    req
    |> request.set_method(metodo)
    |> request.set_body(body)
  let req =
    cabecalhos
    |> list_fold_headers(req)
  let assert Ok(resp) = httpc.send(req)
  resp
}

fn list_fold_headers(
  cabecalhos: List(#(String, String)),
  req: request.Request(String),
) -> request.Request(String) {
  case cabecalhos {
    [] -> req
    [#(k, v), ..resto] ->
      list_fold_headers(resto, request.set_header(req, k, v))
  }
}

pub fn rotas_health_publico_e_detalhado_test() {
  use conn <- sqlight.with_connection("file:rotas_health?mode=memory")
  let #(base, _, _) = iniciar_servidor_amelie(conn)

  let pub_resp = requisitar(http.Get, base <> "/health", [], "")
  pub_resp.status |> should.equal(200)
  string.contains(pub_resp.body, "\"status\":\"ok\"") |> should.be_true
  string.contains(pub_resp.body, "\"beam\"") |> should.be_false

  let det_resp =
    requisitar(
      http.Get,
      base <> "/health",
      [#(ponte_porta.cabecalho_token, bridge_token)],
      "",
    )
  det_resp.status |> should.equal(200)
  string.contains(det_resp.body, "\"whatsapp_bridge\"") |> should.be_true
  string.contains(det_resp.body, "\"beam\"") |> should.be_true
}

pub fn rotas_webhook_whatsapp_autenticacao_erros_e_legenda_on_test() {
  use conn <- sqlight.with_connection("file:rotas_wa?mode=memory")
  let #(base, envios, config_p) = iniciar_servidor_amelie(conn)
  let hdrs = [#(ponte_porta.cabecalho_token, bridge_token)]

  // Sem token -> 401
  let r401 = requisitar(http.Post, base <> "/webhook", [], "{}")
  r401.status |> should.equal(401)

  // Método GET com token -> 405
  let r405 = requisitar(http.Get, base <> "/webhook", hdrs, "")
  r405.status |> should.equal(405)

  // Payload inválido -> 400
  let r400 = requisitar(http.Post, base <> "/webhook", hdrs, "nao-json")
  r400.status |> should.equal(400)

  // Rota inexistente -> 404
  let r404 = requisitar(http.Get, base <> "/desconhecida", [], "")
  r404.status |> should.equal(404)

  // Comando "legenda on" sem ponto -> 202, persiste e entrega via ponte
  let payload =
    "{\"chat_id\":\""
    <> wa_chat
    <> "\",\"from\":\""
    <> wa_chat
    <> "\",\"message_id\":\"M1\",\"text\":\"legenda on\",\"ts\":"
    <> int.to_string(sistema.agora_s())
    <> ",\"em_grupo\":false}"
  let r202 = requisitar(http.Post, base <> "/webhook", hdrs, payload)
  r202.status |> should.equal(202)

  let assert Ok(enviado) = process.receive(envios.whatsapp, 5000)
  string.contains(enviado, "Legenda ativada.") |> should.be_true

  let assert Ok(chat_id) = id_chat.whatsapp(wa_chat)
  let assert Ok(cfg) = config_p.obter(chat_id)
  cfg.legenda_ativo |> should.be_true
}

pub fn rotas_webhook_telegram_e_bridge_event_test() {
  use conn <- sqlight.with_connection("file:rotas_tg_evt?mode=memory")
  let #(base, envios, _) = iniciar_servidor_amelie(conn)
  let tg_hdrs = [#("x-telegram-bot-api-secret-token", tg_secret)]
  let wa_hdrs = [#(ponte_porta.cabecalho_token, bridge_token)]

  // Telegram com caption null
  let tg_privado =
    "{\"update_id\":1,\"message\":{\"message_id\":10,\"date\":"
    <> int.to_string(sistema.agora_s())
    <> ",\"chat\":{\"id\":555,\"type\":\"private\"},\"caption\":null,\"text\":\"ajuda\"}}"
  let r_tg =
    requisitar(http.Post, base <> "/webhook/telegram", tg_hdrs, tg_privado)
  r_tg.status |> should.equal(200)
  r_tg.body |> should.equal("{\"ok\":true}")
  // Aguarda o processamento assíncrono do webhook concluir antes de fechar o SQLite.
  let assert Ok(resposta_ajuda) = process.receive(envios.telegram_admin, 5000)
  string.contains(resposta_ajuda, "tg:555:") |> should.be_true
  string.contains(resposta_ajuda, "Comandos disponíveis") |> should.be_true

  // Telegram em grupo -> 200 ignored
  let tg_grupo =
    "{\"update_id\":2,\"message\":{\"message_id\":11,\"date\":"
    <> int.to_string(sistema.agora_s())
    <> ",\"chat\":{\"id\":-1001,\"type\":\"group\"},\"text\":\"oi\"}}"
  let r_grp =
    requisitar(http.Post, base <> "/webhook/telegram", tg_hdrs, tg_grupo)
  r_grp.status |> should.equal(200)
  r_grp.body |> should.equal("{\"ok\":true,\"ignored\":true}")

  // Bridge event desconhecido -> 400 e não notifica admin
  let r_evt_bad =
    requisitar(
      http.Post,
      base <> "/webhook/bridge-event",
      wa_hdrs,
      "{\"evento\":\"ping\"}",
    )
  r_evt_bad.status |> should.equal(400)
  process.receive(envios.telegram_admin, 50) |> should.be_error

  // Bridge event whatsapp_down -> 200 e alerta admin
  let r_evt_ok =
    requisitar(
      http.Post,
      base <> "/webhook/bridge-event",
      wa_hdrs,
      "{\"evento\":\"whatsapp_down\",\"motivo\":\"LoggedOut\"}",
    )
  r_evt_ok.status |> should.equal(200)
  let assert Ok(alerta) = process.receive(envios.telegram_admin, 1000)
  string.contains(alerta, "tg:777888:") |> should.be_true
  string.contains(alerta, "LoggedOut") |> should.be_true
}
