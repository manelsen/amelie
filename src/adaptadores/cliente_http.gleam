//// Helpers HTTP compartilhados pelos adaptadores externos: perfis explícitos
//// de timeout no `gleam_httpc` e montagem padronizada de requisições JSON.

import gleam/http
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/httpc
import gleam/list
import gleam/result

/// Healthchecks síncronos (não devem travar /health se a ponte congelar).
pub const timeout_saude_ms = 5000

/// Chamadas leves (reações, sinais de digitação, polling rápido de status).
pub const timeout_curto_ms = 10_000

/// Deleção de arquivos remotos (ex.: DELETE na Gemini File API).
pub const timeout_delecao_ms = 60_000

/// Envios normais de mensagens (com folga para o pacer anti-ban da ponte),
/// fetch de páginas e download de mídia.
pub const timeout_envio_ms = 90_000

/// Long polling `getUpdates` do Telegram (usa timeout=25s na query string).
pub const timeout_polling_telegram_ms = 35_000

/// Geração multimodal de IA (alinhado aos 120s do upload FFI).
pub const timeout_ia_ms = 120_000

pub type ErroHttp {
  UrlInvalida
  Transporte(httpc.HttpError)
}

pub fn config_timeout(timeout_ms: Int) -> httpc.Configuration {
  httpc.configure()
  |> httpc.timeout(timeout_ms)
}

pub fn enviar(
  req: Request(String),
  timeout_ms: Int,
) -> Result(Response(String), httpc.HttpError) {
  config_timeout(timeout_ms)
  |> httpc.dispatch(req)
}

pub fn enviar_bits(
  req: Request(BitArray),
  timeout_ms: Int,
) -> Result(Response(BitArray), httpc.HttpError) {
  config_timeout(timeout_ms)
  |> httpc.dispatch_bits(req)
}

pub fn preparar_post_json(
  url: String,
  cabecalhos: List(#(String, String)),
  body: String,
) -> Result(Request(String), Nil) {
  use req <- result.try(request.to(url))
  let req =
    req
    |> request.set_method(http.Post)
    |> request.set_header("content-type", "application/json")
    |> request.set_body(body)
  Ok(
    list.fold(cabecalhos, req, fn(acc, cab) {
      request.set_header(acc, cab.0, cab.1)
    }),
  )
}

pub fn post_json(
  url: String,
  cabecalhos: List(#(String, String)),
  body: String,
  timeout_ms: Int,
) -> Result(Response(String), ErroHttp) {
  use req <- result.try(
    preparar_post_json(url, cabecalhos, body)
    |> result.replace_error(UrlInvalida),
  )
  enviar(req, timeout_ms)
  |> result.map_error(Transporte)
}
