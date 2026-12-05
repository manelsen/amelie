import adaptadores/telegram_http
import dominio/erro
import dominio/id_chat
import gleam/bit_array
import gleam/bytes_tree
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import gleeunit/should
import mist
import portas/telegram_porta
import shell/fila_offline

pub fn normalizar_id_remove_prefixo_tg_test() {
  telegram_http.normalizar_id("tg:924255495")
  |> should.equal("924255495")

  telegram_http.normalizar_id("924255495")
  |> should.equal("924255495")
}

pub fn mapear_emoji_telegram_test() {
  // Emojis de espera usados no WhatsApp mapeados para o padrão permitido no Telegram
  telegram_http.mapear_emoji_telegram("⌛")
  |> should.equal("🤔")

  telegram_http.mapear_emoji_telegram("⏳")
  |> should.equal("🤔")

  // Emoji de conclusão usado no WhatsApp mapeado para 👍 permitido no Telegram
  telegram_http.mapear_emoji_telegram("🆗")
  |> should.equal("👍")

  // Aviso de falha de mídia: ⚠️ não é reação válida no Telegram
  telegram_http.mapear_emoji_telegram("⚠️")
  |> should.equal("😢")

  // Emojis já permitidos ou outros passam inalterados
  telegram_http.mapear_emoji_telegram("👍")
  |> should.equal("👍")

  telegram_http.mapear_emoji_telegram("❤️")
  |> should.equal("❤️")
}

pub fn corpo_mensagem_formatado_usa_html_test() {
  telegram_http.corpo_mensagem(
    [#("chat_id", json.string("1")), #("text", json.string("oi"))],
    True,
  )
  |> should.equal("{\"chat_id\":\"1\",\"text\":\"oi\",\"parse_mode\":\"HTML\"}")
}

// ---------------------------------------------------------------------------
// para_html — **negrito** e tags HTML suportadas viram HTML do Telegram
// ---------------------------------------------------------------------------

pub fn para_html_converte_negrito_duplo_test() {
  telegram_http.para_html("1. **DATA**: ícone de calendário")
  |> should.equal("1. <b>DATA</b>: ícone de calendário")
}

pub fn para_html_escapa_caracteres_especiais_test() {
  telegram_http.para_html("a < b && c > d")
  |> should.equal("a &lt; b &amp;&amp; c &gt; d")
  telegram_http.para_html("**<x>**")
  |> should.equal("<b>&lt;x&gt;</b>")
}

pub fn para_html_preserva_sublinhado_e_asterisco_soltos_test() {
  let literal = "@TUDO_E_GE, ____ / ____ / ____, * PRAZO 5 DIAS, `x`, [a]"
  telegram_http.para_html(literal) |> should.equal(literal)
}

pub fn para_html_nao_mexe_em_cpf_mascarado_test() {
  telegram_http.para_html("CPF ***.866.954-** fim")
  |> should.equal("CPF ***.866.954-** fim")
}

pub fn para_html_ignora_negrito_vazio_com_espaco_ou_quebra_test() {
  telegram_http.para_html("**** e ** x** e **a\nb**")
  |> should.equal("**** e ** x** e **a\nb**")
}

pub fn para_html_converte_paragrafos_html_test() {
  telegram_http.para_html("<p>Primeiro</p><p>Segundo</p>")
  |> should.equal("Primeiro\n\nSegundo\n\n")
}

pub fn para_html_converte_paragrafo_com_quebra_test() {
  let saida = telegram_http.para_html("Primeiro</p>\n<p>Segundo")

  string.contains(saida, "<p") |> should.be_false
  string.contains(saida, "Primeiro") |> should.be_true
  string.contains(saida, "Segundo") |> should.be_true
}

pub fn para_html_preserva_tags_suportadas_test() {
  telegram_http.para_html(
    "<b>negrito</b> <i>itálico</i> <u>sublinhado</u> <s>riscado</s> <code>x</code>",
  )
  |> should.equal(
    "<b>negrito</b> <i>itálico</i> <u>sublinhado</u> <s>riscado</s> <code>x</code>",
  )
}

pub fn para_html_normaliza_aliases_html_test() {
  telegram_http.para_html("<strong>a</strong> <em>b</em> <strike>c</strike>")
  |> should.equal("<b>a</b> <i>b</i> <s>c</s>")
}

pub fn para_html_converte_br_test() {
  telegram_http.para_html("linha 1<br>linha 2")
  |> should.equal("linha 1\nlinha 2")
}

pub fn para_html_liga_com_href_escapado_test() {
  telegram_http.para_html("<a href=\"https://x.test?a=1&b=2\">x</a>")
  |> should.equal("<a href=\"https://x.test?a=1&amp;b=2\">x</a>")
}

pub fn para_html_tag_desconhecida_fica_literal_test() {
  telegram_http.para_html("<x>")
  |> should.equal("&lt;x&gt;")
}

pub fn corpo_mensagem_sem_formatacao_omite_parse_mode_test() {
  let campos = [
    #("chat_id", json.string("1")),
    #("text", json.string("a_b *c")),
    #("reply_to_message_id", json.int(7)),
  ]
  let corpo = telegram_http.corpo_mensagem(campos, False)
  string.contains(corpo, "parse_mode") |> should.be_false
  corpo
  |> should.equal(
    "{\"chat_id\":\"1\",\"text\":\"a_b *c\",\"reply_to_message_id\":7}",
  )
}

// ---------------------------------------------------------------------------
// enviar_partes — reenvio sem repetir o que já chegou
// ---------------------------------------------------------------------------

fn sem_espera(_ms: Int) -> Nil {
  Nil
}

pub fn primeira_parte_falha_sem_retentar_test() {
  let tentativas = process.new_subject()
  telegram_http.enviar_partes(
    ["a", "b"],
    fn(_, i) {
      process.send(tentativas, i)
      Error(erro.comunicacao("telegram status 502"))
    },
    sem_espera,
  )
  |> should.equal(Error(erro.comunicacao("telegram status 502")))
  // Nada chegou: a fila offline pode reenviar tudo.
  process.receive(tentativas, 10) |> should.equal(Ok(0))
  process.receive(tentativas, 10) |> should.be_error
}

pub fn parte_seguinte_retenta_e_passa_test() {
  let falhas = process.new_subject()
  process.send(falhas, Nil)
  telegram_http.enviar_partes(
    ["a", "b"],
    fn(_, i) {
      case i, process.receive(falhas, 0) {
        1, Ok(Nil) -> Error(erro.comunicacao("telegram status 502"))
        _, _ -> Ok(Nil)
      }
    },
    sem_espera,
  )
  |> should.be_ok
}

pub fn parte_seguinte_que_nao_passa_vira_envio_parcial_definitivo_test() {
  let esperas = process.new_subject()
  let textos = process.new_subject()
  let assert Error(e) =
    telegram_http.enviar_partes(
      ["a", "b", "c"],
      fn(texto, i) {
        process.send(textos, texto)
        case i {
          0 -> Ok(Nil)
          _ -> Error(erro.comunicacao("telegram status 502"))
        }
      },
      fn(ms) { process.send(esperas, ms) },
    )
  erro.descricao(e)
  |> string.contains("envio parcial: parte 2 de 3")
  |> should.be_true
  fila_offline.e_erro_definitivo(e) |> should.be_true
  process.receive(esperas, 10) |> should.equal(Ok(1000))
  process.receive(esperas, 10) |> should.equal(Ok(2000))
  // a, b três vezes e, por fim, o aviso de que o resto não chegou.
  list.map([1, 2, 3, 4, 5], fn(_) { process.receive(textos, 10) })
  |> should.equal([
    Ok("a"),
    Ok("b"),
    Ok("b"),
    Ok("b"),
    Ok(telegram_http.aviso_envio_parcial),
  ])
}

pub fn so_a_primeira_parte_cita_a_mensagem_test() {
  let citacao = [#("reply_to_message_id", json.int(7))]
  telegram_http.campos_parte("1", "a", 0, citacao)
  |> json.object
  |> json.to_string
  |> should.equal(
    "{\"chat_id\":\"1\",\"text\":\"a\",\"reply_to_message_id\":7}",
  )
  telegram_http.campos_parte("1", "b", 1, citacao)
  |> json.object
  |> json.to_string
  |> should.equal("{\"chat_id\":\"1\",\"text\":\"b\"}")
}

pub fn criar_e_criar_api_fazem_trim_do_bot_token_test() {
  let caminhos = process.new_subject()
  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      process.send(caminhos, req.path)
      response.new(200)
      |> response.set_header("content-type", "application/json")
      |> response.set_body(mist.Bytes(bytes_tree.from_string("{\"ok\":true}")))
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start
  let assert Ok(numero) = process.receive(porta, 2000)
  let base = "http://127.0.0.1:" <> int.to_string(numero)

  let mensageiro = telegram_http.criar_com_base(base, "  tok123 \n")
  let api = telegram_http.criar_api_com_base(base, "\t tok123  ")

  let chat = id_chat.telegram(42)
  mensageiro.enviar(chat, "oi") |> should.be_ok
  process.receive(caminhos, 1000)
  |> should.equal(Ok("/bottok123/sendRichMessage"))

  api.sinalizar(chat, telegram_porta.Digitando)
  |> should.be_ok
  process.receive(caminhos, 1000)
  |> should.equal(Ok("/bottok123/sendChatAction"))
}

// ---------------------------------------------------------------------------
// Rich messages: a resposta sai como Markdown cru em `sendRichMessage`, e o
// caminho HTML antigo fica de reserva para quando o Telegram recusa o pedido.
// ---------------------------------------------------------------------------

/// Servidor falso da Bot API: registra cada pedido (caminho e corpo) e
/// responde conforme `responder(caminho, corpo)`.
fn bot_api_fake(
  responder: fn(String, String) -> #(Int, String),
) -> #(String, Subject(#(String, String))) {
  let pedidos = process.new_subject()
  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      let corpo = case mist.read_body(req, 1024 * 1024) {
        Ok(r) -> bit_array.to_string(r.body) |> result.unwrap("")
        Error(_) -> ""
      }
      process.send(pedidos, #(req.path, corpo))
      let #(status, resposta) = responder(req.path, corpo)
      response.new(status)
      |> response.set_header("content-type", "application/json")
      |> response.set_body(mist.Bytes(bytes_tree.from_string(resposta)))
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start
  let assert Ok(numero) = process.receive(porta, 2000)
  #("http://127.0.0.1:" <> int.to_string(numero), pedidos)
}

const ok_json = "{\"ok\":true,\"result\":{\"message_id\":9}}"

fn erro_json(status: Int, descricao: String) -> #(Int, String) {
  #(
    status,
    json.object([
      #("ok", json.bool(False)),
      #("error_code", json.int(status)),
      #("description", json.string(descricao)),
    ])
      |> json.to_string,
  )
}

/// O rich recusa com `recusa`; os outros métodos aceitam.
fn rich_recusa(recusa: #(Int, String)) -> fn(String, String) -> #(Int, String) {
  fn(caminho, _corpo) {
    case string.ends_with(caminho, "/sendRichMessage") {
      True -> recusa
      False -> #(200, ok_json)
    }
  }
}

/// Todos os pedidos já recebidos, em ordem. O envio é síncrono: quando
/// `enviar` volta, o servidor já registrou tudo.
fn pedidos_recebidos(
  pedidos: Subject(#(String, String)),
) -> List(#(String, String)) {
  case process.receive(pedidos, 0) {
    Ok(p) -> [p, ..pedidos_recebidos(pedidos)]
    Error(Nil) -> []
  }
}

fn metodos(lista: List(#(String, String))) -> List(String) {
  list.map(lista, fn(p) { p.0 })
}

fn campo_texto(corpo: String, caminho: List(String)) -> Result(String, Nil) {
  json.parse(corpo, decode.at(caminho, decode.string))
  |> result.replace_error(Nil)
}

fn campo_int(corpo: String, caminho: List(String)) -> Result(Int, Nil) {
  json.parse(corpo, decode.at(caminho, decode.int))
  |> result.replace_error(Nil)
}

const markdown_exemplo =
  "**Negrito**, ~~riscado~~ e tabela:\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```gleam\nx < y\n```"

pub fn enviar_usa_send_rich_message_com_markdown_cru_test() {
  let #(base, pedidos) = bot_api_fake(fn(_, _) { #(200, ok_json) })
  let mensageiro = telegram_http.criar_com_base(base, "tok")

  mensageiro.enviar(id_chat.telegram(42), markdown_exemplo) |> should.be_ok

  let assert [#(caminho, corpo)] = pedidos_recebidos(pedidos)
  caminho |> should.equal("/bottok/sendRichMessage")
  campo_texto(corpo, ["chat_id"]) |> should.equal(Ok("42"))
  campo_texto(corpo, ["rich_message", "markdown"])
  |> should.equal(Ok(markdown_exemplo))
  string.contains(corpo, "parse_mode") |> should.be_false
  string.contains(corpo, "\"text\"") |> should.be_false
  string.contains(corpo, "reply_parameters") |> should.be_false
}

pub fn enviar_citando_usa_reply_parameters_test() {
  let #(base, pedidos) = bot_api_fake(fn(_, _) { #(200, ok_json) })
  let mensageiro = telegram_http.criar_com_base(base, "tok")

  mensageiro.enviar_citando(
    id_chat.telegram(42),
    "tg:77",
    id_chat.telegram(42),
    "oi",
  )
  |> should.be_ok

  let assert [#(caminho, corpo)] = pedidos_recebidos(pedidos)
  caminho |> should.equal("/bottok/sendRichMessage")
  campo_int(corpo, ["reply_parameters", "message_id"]) |> should.equal(Ok(77))
  string.contains(corpo, "reply_to_message_id") |> should.be_false
}

pub fn so_a_primeira_parte_rich_cita_a_mensagem_test() {
  let #(base, pedidos) = bot_api_fake(fn(_, _) { #(200, ok_json) })
  let mensageiro = telegram_http.criar_com_base(base, "tok")
  let longo = string.repeat("palavra ", 1000)

  mensageiro.enviar_citando(
    id_chat.telegram(42),
    "77",
    id_chat.telegram(42),
    longo,
  )
  |> should.be_ok

  let assert [#(c1, p1), #(c2, p2), ..] = pedidos_recebidos(pedidos)
  c1 |> should.equal("/bottok/sendRichMessage")
  c2 |> should.equal("/bottok/sendRichMessage")
  campo_int(p1, ["reply_parameters", "message_id"]) |> should.equal(Ok(77))
  string.contains(p2, "reply_parameters") |> should.be_false
}

pub fn rich_recusado_com_400_cai_no_html_test() {
  let #(base, pedidos) =
    bot_api_fake(rich_recusa(erro_json(400, "Bad Request: can't parse")))
  let mensageiro = telegram_http.criar_com_base(base, "tok")

  mensageiro.enviar_citando(
    id_chat.telegram(42),
    "77",
    id_chat.telegram(42),
    "**oi** <x>",
  )
  |> should.be_ok

  let assert [_, #(caminho, corpo)] = pedidos_recebidos(pedidos)
  caminho |> should.equal("/bottok/sendMessage")
  campo_texto(corpo, ["parse_mode"]) |> should.equal(Ok("HTML"))
  campo_texto(corpo, ["text"]) |> should.equal(Ok("<b>oi</b> &lt;x&gt;"))
  campo_int(corpo, ["reply_to_message_id"]) |> should.equal(Ok(77))
}

pub fn rich_e_html_recusados_caem_no_texto_puro_test() {
  let #(base, pedidos) =
    bot_api_fake(fn(caminho, corpo) {
      case
        string.ends_with(caminho, "/sendRichMessage"),
        string.contains(corpo, "parse_mode")
      {
        True, _ -> erro_json(400, "Bad Request: can't parse")
        False, True -> erro_json(400, "Bad Request: can't parse entities")
        False, False -> #(200, ok_json)
      }
    })
  let mensageiro = telegram_http.criar_com_base(base, "tok")

  mensageiro.enviar(id_chat.telegram(42), "**oi**") |> should.be_ok

  let assert [_, _, #(caminho, corpo)] = pedidos_recebidos(pedidos)
  caminho |> should.equal("/bottok/sendMessage")
  string.contains(corpo, "parse_mode") |> should.be_false
  campo_texto(corpo, ["text"]) |> should.equal(Ok("**oi**"))
}

pub fn rich_404_de_servidor_sem_rich_cai_no_html_test() {
  let #(base, pedidos) = bot_api_fake(rich_recusa(erro_json(404, "Not Found")))
  let mensageiro = telegram_http.criar_com_base(base, "tok")

  mensageiro.enviar(id_chat.telegram(42), "oi") |> should.be_ok

  pedidos_recebidos(pedidos)
  |> metodos
  |> should.equal(["/bottok/sendRichMessage", "/bottok/sendMessage"])
}

pub fn rich_message_is_not_modified_nao_cai_no_html_test() {
  let #(base, pedidos) =
    bot_api_fake(
      rich_recusa(erro_json(
        400,
        "Bad Request: message is not modified: specified new message content and reply markup are exactly the same",
      )),
    )
  let mensageiro = telegram_http.criar_com_base(base, "tok")

  mensageiro.enviar(id_chat.telegram(42), "oi") |> should.be_error

  pedidos_recebidos(pedidos)
  |> metodos
  |> should.equal(["/bottok/sendRichMessage"])
}

fn sem_reserva(status: Int, descricao: String) -> Nil {
  let #(base, pedidos) = bot_api_fake(rich_recusa(erro_json(status, descricao)))
  let mensageiro = telegram_http.criar_com_base(base, "tok")

  mensageiro.enviar(id_chat.telegram(42), "oi") |> should.be_error

  pedidos_recebidos(pedidos)
  |> metodos
  |> should.equal(["/bottok/sendRichMessage"])
}

pub fn rich_401_403_429_nao_caem_no_html_test() {
  sem_reserva(401, "Unauthorized")
  sem_reserva(403, "Forbidden: bot was blocked by the user")
  sem_reserva(429, "Too Many Requests: retry after 3")
  sem_reserva(500, "Internal Server Error")
}

pub fn recorrer_ao_html_so_quando_o_telegram_recusou_o_pedido_test() {
  let resp = fn(status, descricao) {
    let #(s, corpo) = erro_json(status, descricao)
    Ok(response.new(s) |> response.set_body(corpo))
  }
  telegram_http.recorrer_ao_html(resp(400, "Bad Request: can't parse"))
  |> should.be_true
  telegram_http.recorrer_ao_html(resp(404, "Not Found")) |> should.be_true
  telegram_http.recorrer_ao_html(resp(
    400,
    "Bad Request: message is not modified",
  ))
  |> should.be_false
  telegram_http.recorrer_ao_html(resp(401, "Unauthorized")) |> should.be_false
  telegram_http.recorrer_ao_html(resp(403, "Forbidden")) |> should.be_false
  telegram_http.recorrer_ao_html(resp(429, "Too Many Requests"))
  |> should.be_false
  telegram_http.recorrer_ao_html(Ok(
    response.new(200) |> response.set_body(ok_json),
  ))
  |> should.be_false
  // Timeout ou rede: o pedido pode ter chegado; repetir duplicaria.
  telegram_http.recorrer_ao_html(Error(erro.comunicacao("timeout")))
  |> should.be_false
  telegram_http.recorrer_ao_html(
    Error(erro.comunicacao("falha ao contatar Telegram")),
  )
  |> should.be_false
}
