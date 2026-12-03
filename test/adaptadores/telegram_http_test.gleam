import adaptadores/telegram_http
import dominio/erro
import dominio/id_chat
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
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
      Error(erro.ErroComunicacao("telegram status 502"))
    },
    sem_espera,
  )
  |> should.equal(Error(erro.ErroComunicacao("telegram status 502")))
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
        1, Ok(Nil) -> Error(erro.ErroComunicacao("telegram status 502"))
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
          _ -> Error(erro.ErroComunicacao("telegram status 502"))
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
  |> should.equal(Ok("/bottok123/sendMessage"))

  api.sinalizar(chat, telegram_porta.Digitando)
  |> should.be_ok
  process.receive(caminhos, 1000)
  |> should.equal(Ok("/bottok123/sendChatAction"))
}
