import adaptadores/cliente_http
import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/httpc
import gleam/int
import gleeunit/should
import mist

pub fn preparar_post_json_monta_metodo_cabecalhos_e_corpo_test() {
  let assert Ok(req) =
    cliente_http.preparar_post_json(
      "http://127.0.0.1:8080/send",
      [#("x-token", "segredo")],
      "{\"ok\":true}",
    )

  req.method |> should.equal(http.Post)
  req.path |> should.equal("/send")
  req.body |> should.equal("{\"ok\":true}")
  request.get_header(req, "content-type")
  |> should.equal(Ok("application/json"))
  request.get_header(req, "x-token") |> should.equal(Ok("segredo"))

  cliente_http.preparar_post_json("://url-invalida", [], "{}")
  |> should.equal(Error(Nil))
}

pub fn post_json_respeita_timeout_explicito_test() {
  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      let assert Ok(lido) = mist.read_body(req, 1024 * 64)
      let assert Ok(corpo) = bit_array.to_string(lido.body)
      case req.path {
        "/lento" -> {
          process.sleep(300)
          response.new(200)
          |> response.set_body(mist.Bytes(bytes_tree.from_string("tarde")))
        }
        _ ->
          response.new(200)
          |> response.set_header("content-type", "application/json")
          |> response.set_body(mist.Bytes(bytes_tree.from_string(corpo)))
      }
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start
  let assert Ok(numero) = process.receive(porta, 2000)
  let base = "http://127.0.0.1:" <> int.to_string(numero)

  let assert Ok(resp) =
    cliente_http.post_json(
      base <> "/eco",
      [#("x-teste", "1")],
      "{\"msg\":\"oi\"}",
      2000,
    )
  resp.status |> should.equal(200)
  resp.body |> should.equal("{\"msg\":\"oi\"}")

  cliente_http.post_json(base <> "/lento", [], "{}", 50)
  |> should.equal(Error(cliente_http.Transporte(httpc.ResponseTimeout)))
}

pub fn timeout_delecao_remota_e_60s_test() {
  cliente_http.timeout_delecao_ms |> should.equal(60_000)
  { cliente_http.timeout_delecao_ms > cliente_http.timeout_curto_ms }
  |> should.be_true
}
