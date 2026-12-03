import adaptadores/whatsmeow_http
import dominio/erro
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
import portas/armazenamento_porta.{ArmazenamentoPorta}
import portas/ponte_porta
import shell/saude
import shell/sistema

fn iniciar_ponte_falsa(
  handler: fn(request.Request(mist.Connection)) ->
    response.Response(mist.ResponseData),
) -> String {
  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(handler)
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start
  let assert Ok(numero) = process.receive(porta, 2000)
  "http://127.0.0.1:" <> int.to_string(numero)
}

fn resp_json(
  status: Int,
  body: String,
) -> response.Response(mist.ResponseData) {
  response.new(status)
  |> response.set_header("content-type", "application/json")
  |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
}

pub fn pedir_codigo_pareamento_recusa_401_mesmo_com_campo_code_test() {
  let url =
    iniciar_ponte_falsa(fn(req) {
      req.path |> should.equal("/pair-phone")
      resp_json(
        401,
        "{\"ok\":false,\"code\":\"unauthorized\",\"error\":\"autenticação necessária\"}",
      )
    })
  let conn = whatsmeow_http.Conexao(url: url, token: "token-teste")

  whatsmeow_http.pedir_codigo_pareamento(conn, "5531999990000")
  |> should.equal(Error(erro.entrega_recusada("autenticação necessária")))
}

pub fn pedir_codigo_pareamento_200_envia_token_e_retorna_codigo_test() {
  let token_recebido = process.new_subject()
  let url =
    iniciar_ponte_falsa(fn(req) {
      let cab = request.get_header(req, ponte_porta.cabecalho_token)
      process.send(token_recebido, cab)
      let assert Ok(lido) = mist.read_body(req, 1024 * 64)
      let assert Ok(corpo) = bit_array.to_string(lido.body)
      corpo |> should.equal("{\"phone\":\"5531999990000\"}")
      resp_json(200, "{\"ok\":true,\"code\":\"ABCD-1234\"}")
    })
  let conn = whatsmeow_http.Conexao(url: url, token: "meu-token-secreto")

  whatsmeow_http.pedir_codigo_pareamento(conn, "5531999990000")
  |> should.equal(Ok("ABCD-1234"))
  process.receive(token_recebido, 1000)
  |> should.equal(Ok(Ok("meu-token-secreto")))
}

pub fn pedir_codigo_pareamento_e_resetar_abortam_em_url_invalida_test() {
  let conn = whatsmeow_http.Conexao(url: "://url-invalida", token: "segredo")
  whatsmeow_http.pedir_codigo_pareamento(conn, "5531999990000")
  |> should.equal(Error(erro.comunicacao("URL do bridge inválida")))
  whatsmeow_http.resetar_sessao(conn, "")
  |> should.equal(Error(erro.comunicacao("URL do bridge inválida")))
}

pub fn resetar_sessao_trata_200_e_erro_json_test() {
  let url =
    iniciar_ponte_falsa(fn(req) {
      req.method |> should.equal(http.Post)
      req.path |> should.equal("/reset-session")
      let assert Ok(lido) = mist.read_body(req, 1024 * 64)
      let assert Ok(corpo) = bit_array.to_string(lido.body)
      case corpo {
        "{}" -> resp_json(200, "{\"ok\":true}")
        _ -> resp_json(500, "{\"error\":\"falha interna na ponte\"}")
      }
    })
  let conn = whatsmeow_http.Conexao(url: url, token: "tok")

  whatsmeow_http.resetar_sessao(conn, "") |> should.equal(Ok(Nil))
  whatsmeow_http.resetar_sessao(conn, "5531999990000")
  |> should.equal(Error(erro.comunicacao("falha interna na ponte")))
}

pub fn health_nao_trava_quando_ponte_congela_com_timeout_curto_test() {
  let url =
    iniciar_ponte_falsa(fn(_req) {
      process.sleep(500)
      resp_json(200, "{\"connected\":true,\"logged_in\":true}")
    })
  let conn = whatsmeow_http.Conexao(url: url, token: "tok")
  let ponte = whatsmeow_http.criar_ponte_com_timeout(conn, 100)
  let arm = ArmazenamentoPorta(verificar: fn() { Ok(Nil) })

  let inicio = sistema.agora_ms()
  let #(codigo, corpo) = saude.publica(arm, ponte)
  let decorrido = sistema.agora_ms() - inicio

  codigo |> should.equal(200)
  corpo |> should.equal("{\"status\":\"degraded\"}")
  { decorrido < 400 } |> should.be_true
}

pub fn erro_estruturado_preserva_codigo_e_mensagem_test() {
  let body =
    "{\"ok\":false,\"code\":\"whatsapp_logged_out\",\"error\":\"sessão removida (401); novo pareamento necessário\"}"

  whatsmeow_http.descrever_erro_http(503, body)
  |> should.equal(
    "whatsmeow retornou status 503 [whatsapp_logged_out]: sessão removida (401); novo pareamento necessário",
  )
}

pub fn erro_textual_legado_e_preservado_test() {
  whatsmeow_http.descrever_erro_http(500, "send failed\n")
  |> should.equal("whatsmeow retornou status 500: send failed")
}

pub fn erro_sem_corpo_mantem_status_test() {
  whatsmeow_http.descrever_erro_http(502, "")
  |> should.equal("whatsmeow retornou status 502")
}

pub fn erro_de_conexao_preserva_causas_ipv4_e_ipv6_test() {
  whatsmeow_http.descrever_erro_transporte(httpc.FailedToConnect(
    httpc.Posix("econnrefused"),
    httpc.TlsAlert("unknown_ca", "certificado não confiável"),
  ))
  |> should.equal(
    "falha ao conectar ao whatsmeow bridge (IPv4: POSIX econnrefused; IPv6: TLS unknown_ca (certificado não confiável))",
  )
}

pub fn erro_de_timeout_e_explicito_test() {
  whatsmeow_http.descrever_erro_transporte(httpc.ResponseTimeout)
  |> should.equal("timeout aguardando resposta do whatsmeow bridge")
}
