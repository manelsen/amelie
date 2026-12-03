// Adaptador HTTP para o bridge Whatsmeow (Go).
// Implementa MensageiroPorta e PontePorta chamando o microserviço local.

import adaptadores/cliente_http
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import gleam/dynamic/decode
import gleam/http
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/httpc
import gleam/int
import gleam/json
import gleam/result
import gleam/string
import portas/mensageiro_porta.{type MensageiroPorta, MensageiroPorta}
import portas/ponte_porta.{
  type PontePorta, type StatusPonte, PontePorta, StatusPonte,
}

/// Onde fica a ponte e o segredo que autentica cada requisição a ela.
pub type Conexao {
  Conexao(url: String, token: String)
}

fn autenticar(req: Request(a), conexao: Conexao) -> Request(a) {
  request.set_header(req, ponte_porta.cabecalho_token, conexao.token)
}

pub fn criar(conexao: Conexao) -> MensageiroPorta {
  MensageiroPorta(
    enviar: fn(chat_id, texto) { enviar_mensagem(conexao, chat_id, texto) },
    enviar_citando: fn(chat_id, quoted_id, quoted_sender, texto) {
      enviar_citando(conexao, chat_id, quoted_id, quoted_sender, texto)
    },
    reagir: fn(chat_id, message_id, sender, emoji) {
      reagir(conexao, chat_id, message_id, sender, emoji)
    },
  )
}

pub fn criar_ponte(conexao: Conexao) -> PontePorta {
  criar_ponte_com_timeout(conexao, cliente_http.timeout_saude_ms)
}

pub fn criar_ponte_com_timeout(
  conexao: Conexao,
  timeout_saude_ms: Int,
) -> PontePorta {
  PontePorta(
    checar_status: fn() { checar_status_com_timeout(conexao, timeout_saude_ms) },
    pedir_codigo_pareamento: fn(telefone) {
      pedir_codigo_pareamento(conexao, telefone)
    },
    resetar_sessao: fn(telefone) { resetar_sessao(conexao, telefone) },
    buscar_pagina: fn(url) { buscar_pagina(conexao, url) },
  )
}

fn enviar_citando(
  conexao: Conexao,
  chat_id: IdChat,
  quoted_id: String,
  quoted_sender: IdChat,
  texto: String,
) -> Result(Nil, Erro) {
  let body =
    json.object([
      #("chat_id", json.string(id_chat.para_texto(chat_id))),
      #("text", json.string(texto)),
      #("quoted_message_id", json.string(quoted_id)),
      #("quoted_sender", json.string(id_chat.para_texto(quoted_sender))),
    ])
    |> json.to_string
  post(conexao, body)
}

fn enviar_mensagem(
  conexao: Conexao,
  chat_id: IdChat,
  texto: String,
) -> Result(Nil, Erro) {
  let body =
    json.object([
      #("chat_id", json.string(id_chat.para_texto(chat_id))),
      #("text", json.string(texto)),
    ])
    |> json.to_string
  post(conexao, body)
}

fn reagir(
  conexao: Conexao,
  chat_id: IdChat,
  message_id: String,
  sender: IdChat,
  emoji: String,
) -> Result(Nil, Erro) {
  let body =
    json.object([
      #("chat_id", json.string(id_chat.para_texto(chat_id))),
      #("message_id", json.string(message_id)),
      #("sender", json.string(id_chat.para_texto(sender))),
      #("emoji", json.string(emoji)),
    ])
    |> json.to_string
  use resp <- result.try(post_autenticado_erro(
    conexao,
    "/react",
    body,
    cliente_http.timeout_curto_ms,
  ))
  interpretar_resposta(resp.status, resp.body)
}

fn post(conexao: Conexao, body: String) -> Result(Nil, Erro) {
  use resp <- result.try(post_autenticado_erro(
    conexao,
    "/send",
    body,
    cliente_http.timeout_envio_ms,
  ))
  interpretar_resposta(resp.status, resp.body)
}

fn post_autenticado(
  conexao: Conexao,
  rota: String,
  body: String,
  timeout_ms: Int,
) -> Result(Response(String), cliente_http.ErroHttp) {
  cliente_http.post_json(
    conexao.url <> rota,
    [#(ponte_porta.cabecalho_token, conexao.token)],
    body,
    timeout_ms,
  )
}

fn post_autenticado_erro(
  conexao: Conexao,
  rota: String,
  body: String,
  timeout_ms: Int,
) -> Result(Response(String), Erro) {
  post_autenticado(conexao, rota, body, timeout_ms)
  |> result.map_error(fn(e) {
    case e {
      cliente_http.UrlInvalida -> erro.ErroComunicacao("URL do bridge inválida")
      cliente_http.Transporte(err) ->
        erro.ErroComunicacao(descrever_erro_transporte(err))
    }
  })
}

fn interpretar_resposta(status: Int, body: String) -> Result(Nil, Erro) {
  case status {
    200 -> Ok(Nil)
    status -> Error(erro.ErroComunicacao(descrever_erro_http(status, body)))
  }
}

pub fn descrever_erro_http(status: Int, body: String) -> String {
  let prefixo = "whatsmeow retornou status " <> int.to_string(status)
  let decoder = {
    use codigo <- decode.then(decode.at(["code"], decode.string))
    use mensagem <- decode.then(decode.at(["error"], decode.string))
    decode.success(#(codigo, mensagem))
  }

  case json.parse(body, decoder) {
    Ok(#(codigo, mensagem)) -> prefixo <> " [" <> codigo <> "]: " <> mensagem
    Error(_) ->
      case string.trim(body) {
        "" -> prefixo
        detalhes -> prefixo <> ": " <> detalhes
      }
  }
}

pub fn descrever_erro_transporte(error: httpc.HttpError) -> String {
  case error {
    httpc.InvalidUtf8Response ->
      "resposta do whatsmeow bridge contém texto UTF-8 inválido"
    httpc.ResponseTimeout -> "timeout aguardando resposta do whatsmeow bridge"
    httpc.FailedToConnect(ipv4, ipv6) ->
      "falha ao conectar ao whatsmeow bridge (IPv4: "
      <> descrever_erro_conexao(ipv4)
      <> "; IPv6: "
      <> descrever_erro_conexao(ipv6)
      <> ")"
  }
}

fn descrever_erro_conexao(error: httpc.ConnectError) -> String {
  case error {
    httpc.Posix(codigo) -> "POSIX " <> codigo
    httpc.TlsAlert(codigo, detalhes) ->
      "TLS " <> codigo <> " (" <> detalhes <> ")"
  }
}

pub fn checar_status(conexao: Conexao) -> Result(StatusPonte, Erro) {
  checar_status_com_timeout(conexao, cliente_http.timeout_saude_ms)
}

pub fn checar_status_com_timeout(
  conexao: Conexao,
  timeout_ms: Int,
) -> Result(StatusPonte, Erro) {
  use req <- result.try(
    request.to(conexao.url <> "/health")
    |> result.map_error(fn(_) { erro.ErroComunicacao("url inválida") }),
  )
  let req = req |> request.set_method(http.Get)
  use resp <- result.try(
    cliente_http.enviar(autenticar(req, conexao), timeout_ms)
    |> result.map_error(fn(err) {
      erro.ErroComunicacao(descrever_erro_transporte(err))
    }),
  )
  let decoder = {
    use conectado <- decode.optional_field("connected", True, decode.bool)
    use logged_in <- decode.optional_field("logged_in", False, decode.bool)
    decode.success(StatusPonte(conectado: conectado, logado: logged_in))
  }
  // Sem checar o status, um 401 (token errado) com corpo JSON passava por
  // "conectado, não pareado".
  case resp.status {
    200 ->
      json.parse(resp.body, decoder)
      |> result.map_error(fn(_) {
        erro.ErroComunicacao("resposta de health inválida")
      })
    status ->
      Error(erro.ErroComunicacao(descrever_erro_http(status, resp.body)))
  }
}

pub fn pedir_codigo_pareamento(
  conexao: Conexao,
  phone: String,
) -> Result(String, String) {
  let body =
    json.object([#("phone", json.string(phone))])
    |> json.to_string
  case
    post_autenticado(
      conexao,
      "/pair-phone",
      body,
      cliente_http.timeout_envio_ms,
    )
  {
    Error(cliente_http.UrlInvalida) -> Error("URL do bridge inválida")
    Error(cliente_http.Transporte(err)) -> Error(descrever_erro_transporte(err))
    Ok(resp) -> {
      let decoder_sucesso = decode.at(["code"], decode.string)
      let decoder_erro = decode.at(["error"], decode.string)
      case resp.status {
        200 ->
          case json.parse(resp.body, decoder_sucesso) {
            Ok(code) if code != "" -> Ok(code)
            _ -> Error("resposta sem código de pareamento")
          }
        status ->
          case json.parse(resp.body, decoder_erro) {
            Ok(msg) -> Error(msg)
            Error(_) -> Error("status " <> int.to_string(status))
          }
      }
    }
  }
}

pub fn resetar_sessao(conexao: Conexao, phone: String) -> Result(Nil, String) {
  let body = case phone {
    "" -> "{}"
    p ->
      json.object([#("phone", json.string(p))])
      |> json.to_string
  }
  case
    post_autenticado(
      conexao,
      "/reset-session",
      body,
      cliente_http.timeout_envio_ms,
    )
  {
    Error(cliente_http.UrlInvalida) -> Error("URL do bridge inválida")
    Error(cliente_http.Transporte(err)) -> Error(descrever_erro_transporte(err))
    Ok(resp) -> {
      case resp.status {
        200 -> Ok(Nil)
        status ->
          case json.parse(resp.body, decode.at(["error"], decode.string)) {
            Ok(msg) -> Error(msg)
            Error(_) -> Error("status " <> int.to_string(status))
          }
      }
    }
  }
}

/// O bridge resolve e fixa o IP público de cada conexão e redirecionamento.
pub fn buscar_pagina(conexao: Conexao, url: String) -> Result(String, Erro) {
  let body = json.object([#("url", json.string(url))]) |> json.to_string
  use resp <- result.try(post_autenticado_erro(
    conexao,
    "/fetch",
    body,
    cliente_http.timeout_envio_ms,
  ))
  case resp.status {
    200 -> Ok(resp.body)
    _ ->
      Error(erro.ErroComunicacao("Não foi possível buscar a página pública."))
  }
}
