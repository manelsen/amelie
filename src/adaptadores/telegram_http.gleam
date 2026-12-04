// Adaptador HTTP para a Telegram Bot API.
// Implementa MensageiroPorta e TelegramPorta chamando api.telegram.org.

import adaptadores/cliente_http
import adaptadores/telegram_webhook
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/texto_partes
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import logging
import portas/mensageiro_porta.{type MensageiroPorta, MensageiroPorta}
import portas/telegram_porta.{
  type AcaoChat, type RespostaPolling, type TelegramPorta, FalhaPolling,
  NovosUpdates, OutraInstancia, TelegramPorta, WebhookAtivo,
}

const base_url = "https://api.telegram.org"

pub fn criar(bot_token: String) -> MensageiroPorta {
  criar_com_base(base_url, bot_token)
}

pub fn criar_com_base(base: String, bot_token: String) -> MensageiroPorta {
  let bot_token = string.trim(bot_token)
  MensageiroPorta(
    enviar: fn(chat_id, texto) {
      enviar_mensagem_base(base, bot_token, chat_id, texto)
    },
    enviar_citando: fn(chat_id, quoted_id, _quoted_sender, texto) {
      enviar_citando_base(base, bot_token, chat_id, quoted_id, texto)
    },
    reagir: fn(chat_id, message_id, _sender, emoji) {
      reagir_base(base, bot_token, chat_id, message_id, emoji)
    },
  )
}

pub fn criar_api(bot_token: String) -> TelegramPorta {
  criar_api_com_base(base_url, bot_token)
}

pub fn criar_api_com_base(base: String, bot_token: String) -> TelegramPorta {
  let bot_token = string.trim(bot_token)
  TelegramPorta(
    obter_updates: fn(offset) { obter_updates_base(base, bot_token, offset) },
    sinalizar: fn(chat_id, acao) {
      enviar_acao_chat_base(base, bot_token, chat_id, nome_acao(acao))
    },
    baixar_arquivo: fn(file_id) {
      baixar_arquivo_base(base, bot_token, file_id)
    },
  )
}

fn nome_acao(acao: AcaoChat) -> String {
  case acao {
    telegram_porta.Digitando -> "typing"
    telegram_porta.EnviandoFoto -> "upload_photo"
    telegram_porta.EnviandoAudio -> "upload_voice"
    telegram_porta.EnviandoVideo -> "upload_video"
    telegram_porta.EnviandoDocumento -> "upload_document"
    telegram_porta.EscolhendoFigurinha -> "choose_sticker"
  }
}

// ---------------------------------------------------------------------------
// Long polling (getUpdates)
// ---------------------------------------------------------------------------

/// Espera até 25 s por updates a partir de `offset`.
pub fn obter_updates(bot_token: String, offset: Int) -> RespostaPolling {
  obter_updates_base(base_url, string.trim(bot_token), offset)
}

fn obter_updates_base(
  base: String,
  bot_token: String,
  offset: Int,
) -> RespostaPolling {
  let url =
    base
    <> "/bot"
    <> bot_token
    <> "/getUpdates?timeout=25&offset="
    <> int.to_string(offset)
  case request.to(url) {
    Error(_) -> FalhaPolling(aviso: None, esperar_ms: 2000)
    Ok(req) ->
      case
        cliente_http.enviar(
          request.set_method(req, http.Get),
          cliente_http.timeout_polling_telegram_ms,
        )
      {
        Ok(resp) if resp.status == 200 ->
          case telegram_webhook.extrair_updates(resp.body) {
            Ok(eventos) -> NovosUpdates(eventos)
            Error(e) ->
              FalhaPolling(
                aviso: Some(
                  "Telegram poller: falha ao extrair updates: "
                  <> erro.descricao(e),
                ),
                esperar_ms: 1000,
              )
          }
        Ok(resp) if resp.status == 409 ->
          case string.contains(resp.body, "webhook is active") {
            True -> WebhookAtivo
            False -> OutraInstancia
          }
        Ok(resp) ->
          FalhaPolling(
            aviso: Some(
              "Telegram poller: status inesperado "
              <> int.to_string(resp.status),
            ),
            esperar_ms: 2000,
          )
        // Erro de rede ou timeout de conexão — normal em conexões long-polling
        Error(_) -> FalhaPolling(aviso: None, esperar_ms: 1000)
      }
  }
}

// ---------------------------------------------------------------------------
// Download de mídia via Bot API (getFile + HTTP GET)
// ---------------------------------------------------------------------------

pub fn baixar_arquivo(
  bot_token: String,
  file_id: String,
) -> Result(BitArray, Erro) {
  baixar_arquivo_base(base_url, string.trim(bot_token), file_id)
}

fn baixar_arquivo_base(
  base: String,
  bot_token: String,
  file_id: String,
) -> Result(BitArray, Erro) {
  // 1. Chama getFile para obter file_path
  use file_path <- result.try(obter_caminho_arquivo_base(
    base,
    bot_token,
    file_id,
  ))
  // 2. Baixa o arquivo
  let url = base <> "/file/bot" <> bot_token <> "/" <> file_path
  use req <- result.try(
    request.to(url)
    |> result.map_error(fn(_) { erro.comunicacao("url inválida") }),
  )
  let req = request.set_body(req, <<>>)
  use resp <- result.try(
    cliente_http.enviar_bits(req, cliente_http.timeout_envio_ms)
    |> result.map_error(fn(_) {
      erro.comunicacao("falha ao baixar arquivo do Telegram")
    }),
  )
  case resp.status {
    200 -> Ok(resp.body)
    status ->
      Error(erro.comunicacao(
        "Telegram retornou status "
        <> int.to_string(status)
        <> " ao baixar arquivo",
      ))
  }
}

// ---------------------------------------------------------------------------
// Internos
// ---------------------------------------------------------------------------

/// ID do chat como a Bot API espera. Um JID do WhatsApp aqui é erro de
/// roteamento.
fn destino(chat_id: IdChat) -> Result(String, Erro) {
  id_chat.numero_telegram(chat_id)
  |> result.map(int.to_string)
  |> result.replace_error(erro.entrega_recusada(
    "chat do WhatsApp roteado para o Telegram",
  ))
}

pub fn normalizar_id(id: String) -> String {
  case string.starts_with(id, "tg:") {
    True -> string.drop_start(id, 3)
    False -> id
  }
}

pub fn enviar_acao_chat(
  bot_token: String,
  chat_id: IdChat,
  action: String,
) -> Result(Nil, Erro) {
  enviar_acao_chat_base(base_url, string.trim(bot_token), chat_id, action)
}

fn enviar_acao_chat_base(
  base: String,
  bot_token: String,
  chat_id: IdChat,
  action: String,
) -> Result(Nil, Erro) {
  use target_id <- result.try(destino(chat_id))
  let body =
    json.object([
      #("chat_id", json.string(target_id)),
      #("action", json.string(action)),
    ])
    |> json.to_string
  post_base(
    base,
    bot_token,
    "/sendChatAction",
    body,
    cliente_http.timeout_curto_ms,
  )
}

pub fn enviar_mensagem(
  bot_token: String,
  chat_id: IdChat,
  texto: String,
) -> Result(Nil, Erro) {
  enviar_mensagem_base(base_url, string.trim(bot_token), chat_id, texto)
}

fn enviar_mensagem_base(
  base: String,
  bot_token: String,
  chat_id: IdChat,
  texto: String,
) -> Result(Nil, Erro) {
  use target_id <- result.try(destino(chat_id))
  enviar_em_partes_base(base, bot_token, target_id, texto, [])
}

fn enviar_citando_base(
  base: String,
  bot_token: String,
  chat_id: IdChat,
  quoted_id: String,
  texto: String,
) -> Result(Nil, Erro) {
  use target_id <- result.try(destino(chat_id))
  let reply_id = int.parse(normalizar_id(quoted_id)) |> result.unwrap(0)
  enviar_em_partes_base(base, bot_token, target_id, texto, [
    #("reply_to_message_id", json.int(reply_id)),
  ])
}

/// O Telegram recusa mensagens acima de 4096 caracteres. A resposta longa
/// sai em partes; só a primeira cita a mensagem original.
fn enviar_em_partes_base(
  base: String,
  bot_token: String,
  target_id: String,
  texto: String,
  extras_primeira: List(#(String, json.Json)),
) -> Result(Nil, Erro) {
  texto_partes.dividir(texto, texto_partes.limite_telegram)
  |> enviar_partes(
    fn(parte, i) {
      let campos = campos_parte(target_id, _, i, extras_primeira)
      enviar_texto_base(base, bot_token, parte, campos)
    },
    process.sleep,
  )
}

/// Campos de `sendMessage` da parte `i`; só a primeira leva os extras
/// (a citação da mensagem original).
pub fn campos_parte(
  target_id: String,
  parte: String,
  i: Int,
  extras_primeira: List(#(String, json.Json)),
) -> List(#(String, json.Json)) {
  let extras = case i {
    0 -> extras_primeira
    _ -> []
  }
  [
    #("chat_id", json.string(target_id)),
    #("text", json.string(parte)),
    ..extras
  ]
}

/// Enviado quando parte da resposta já chegou e o restante não passou: sem
/// ele o usuário ficaria com a resposta cortada sem saber.
pub const aviso_envio_parcial =
  "⚠️ Não consegui enviar o restante desta resposta."

/// Esperas entre as tentativas de uma parte que não é a primeira.
const esperas_parte_ms = [1000, 2000]

/// Envia as partes em ordem. A primeira tenta uma vez: se falhar, nada
/// chegou, e a fila offline pode reenviar o texto inteiro. Depois que uma
/// parte chegou, reenviar o texto inteiro repetiria o começo para o usuário;
/// por isso as seguintes tentam de novo aqui. Se ainda falharem, uma última
/// tentativa leva `aviso_envio_parcial`, e o erro sai como "envio parcial",
/// que a fila offline trata como definitivo.
pub fn enviar_partes(
  partes: List(String),
  enviar_parte: fn(String, Int) -> Result(Nil, Erro),
  esperar: fn(Int) -> Nil,
) -> Result(Nil, Erro) {
  let total = list.length(partes)
  list.index_map(partes, fn(parte, i) { #(parte, i) })
  |> list.try_each(fn(item) {
    let #(parte, i) = item
    case i {
      0 -> enviar_parte(parte, 0)
      _ ->
        tentar_com_esperas(
          fn() { enviar_parte(parte, i) },
          esperas_parte_ms,
          esperar,
        )
        |> result.map_error(fn(e) {
          let _ = enviar_parte(aviso_envio_parcial, total)
          erro.entrega_recusada(
            "envio parcial: parte "
            <> int.to_string(i + 1)
            <> " de "
            <> int.to_string(total)
            <> " não foi aceita: "
            <> erro.descricao(e),
          )
        })
    }
  })
}

fn tentar_com_esperas(
  tentativa: fn() -> Result(Nil, Erro),
  esperas: List(Int),
  esperar: fn(Int) -> Nil,
) -> Result(Nil, Erro) {
  case tentativa(), esperas {
    Ok(Nil), _ -> Ok(Nil)
    Error(e), [] -> Error(e)
    Error(_), [ms, ..resto] -> {
      esperar(ms)
      tentar_com_esperas(tentativa, resto, esperar)
    }
  }
}

/// Corpo de `sendMessage`. Com `formatado`, acrescenta `parse_mode` HTML:
/// o texto deve ter passado por `para_html`.
pub fn corpo_mensagem(
  campos: List(#(String, json.Json)),
  formatado: Bool,
) -> String {
  case formatado {
    True -> list.append(campos, [#("parse_mode", json.string("HTML"))])
    False -> campos
  }
  |> json.object
  |> json.to_string
}

/// Envia com formatação HTML. Se o Telegram recusar (400), reenvia o texto
/// original sem `parse_mode`.
fn enviar_texto_base(
  base: String,
  bot_token: String,
  parte: String,
  campos: fn(String) -> List(#(String, json.Json)),
) -> Result(Nil, Erro) {
  use resp <- result.try(enviar_post_mensagem(base, bot_token, parte, campos))
  case resp.status {
    400 -> {
      logging.log(
        logging.Info,
        "Telegram recusou formatação; reenviando sem formatação: " <> resp.body,
      )
      post_base(
        base,
        bot_token,
        "/sendMessage",
        corpo_mensagem(campos(parte), False),
        cliente_http.timeout_envio_ms,
      )
    }
    _ -> checar_resposta("/sendMessage", resp)
  }
}

fn enviar_post_mensagem(
  base: String,
  bot_token: String,
  parte: String,
  campos: fn(String) -> List(#(String, json.Json)),
) -> Result(response.Response(String), Erro) {
  enviar_post_base(
    base,
    bot_token,
    "/sendMessage",
    corpo_mensagem(campos(para_html(parte)), True),
    cliente_http.timeout_envio_ms,
  )
}

/// Prepara o texto da IA para `parse_mode` HTML do Telegram. Converte
/// `**negrito**`, preserva as tags suportadas (`b`, `i`, `u`, `s`, `code`,
/// `pre`, `blockquote`, `a`) e traduz blocos HTML (`<p>`, `<br>`, `div`,
/// listas e títulos) para quebras de linha. Texto solto é escapado; tags
/// desconhecidas ficam literais.
pub fn para_html(texto: String) -> String {
  html_loop(string.to_graphemes(texto), "", [])
  |> list.reverse
  |> string.concat
}

fn html_loop(
  grafemas: List(String),
  anterior: String,
  acc: List(String),
) -> List(String) {
  case grafemas {
    [] -> acc
    ["<", ..resto] ->
      case parse_tag_html(resto) {
        Ok(#(tag, depois)) ->
          case tag_para_telegram(tag) {
            Some(html) -> html_loop(depois, ">", [html, ..acc])
            None ->
              html_loop(depois, ">", [
                "&lt;" <> escapar_html(tag) <> "&gt;",
                ..acc
              ])
          }
        Error(Nil) -> html_loop(resto, "<", ["&lt;", ..acc])
      }
    ["*", "*", ..resto] if anterior != "*" ->
      case negrito(resto, []) {
        Ok(#(conteudo, depois)) -> {
          let negrito = "<b>" <> escapar_html(conteudo) <> "</b>"
          html_loop(depois, "*", [negrito, ..acc])
        }
        Error(Nil) -> html_loop(["*", ..resto], "*", ["*", ..acc])
      }
    [g, ..resto] -> html_loop(resto, g, [escapar_html(g), ..acc])
  }
}

/// Conteúdo de um `**negrito**` a partir do que vem depois do `**` de
/// abertura: sem `*` nem quebra de linha, não vazio, sem espaço nas pontas,
/// e o `**` de fechamento não pode ser seguido de outro `*`.
fn negrito(
  grafemas: List(String),
  acc: List(String),
) -> Result(#(String, List(String)), Nil) {
  case grafemas {
    ["*", "*", "*", ..] -> Error(Nil)
    ["*", "*", ..depois] -> {
      let conteudo = list.reverse(acc) |> string.concat
      case conteudo != "" && string.trim(conteudo) == conteudo {
        True -> Ok(#(conteudo, depois))
        False -> Error(Nil)
      }
    }
    [] | ["*", ..] | ["\n", ..] | ["\r\n", ..] -> Error(Nil)
    [g, ..resto] -> negrito(resto, [g, ..acc])
  }
}

/// Tag HTML que começa logo depois do `<`. `/` só vale se vier de uma letra
/// (`</p>`); `< b` e `<3` continuam sendo texto literal.
fn parse_tag_html(resto: List(String)) -> Result(#(String, List(String)), Nil) {
  case inicio_tag(resto) {
    False -> Error(Nil)
    True -> {
      let #(tag, depois) = list.split_while(resto, fn(g) { g != ">" })
      case depois {
        [">", ..resto_depois] -> Ok(#(string.concat(tag), resto_depois))
        _ -> Error(Nil)
      }
    }
  }
}

fn inicio_tag(resto: List(String)) -> Bool {
  case resto {
    [primeiro, segundo, ..] ->
      eh_letra(primeiro) || primeiro == "/" && eh_letra(segundo)
    [primeiro, ..] -> eh_letra(primeiro)
    _ -> False
  }
}

fn eh_letra(g: String) -> Bool {
  string.uppercase(g) != g || string.lowercase(g) != g
}

/// Traduz uma tag para o subconjunto HTML aceito pelo Telegram. `None`
/// mantém a tag como texto literal (escapada), sem inventar semântica.
fn tag_para_telegram(tag: String) -> Option(String) {
  let limpa = string.trim(tag)
  let fechamento = string.starts_with(limpa, "/")
  let sem_barra = case fechamento {
    True -> string.drop_start(limpa, 1)
    False -> limpa
  }
  let nome = case string.split_once(sem_barra, " ") {
    Ok(#(nome, _)) -> nome
    Error(_) -> sem_barra
  }
  let nome = case string.ends_with(nome, "/") {
    True -> string.drop_end(nome, 1)
    False -> nome
  }
  case string.lowercase(nome) {
    "p" ->
      Some(case fechamento {
        True -> "\n\n"
        False -> ""
      })
    "br" -> Some("\n")
    "div"
    | "li"
    | "tr"
    | "ul"
    | "ol"
    | "table"
    | "thead"
    | "tbody"
    | "section"
    | "article"
    | "header"
    | "footer" ->
      Some(case fechamento {
        True -> "\n"
        False -> ""
      })
    "td" | "th" ->
      Some(case fechamento {
        True -> " "
        False -> ""
      })
    "h1" | "h2" | "h3" | "h4" | "h5" | "h6" ->
      Some(case fechamento {
        True -> "</b>\n"
        False -> "<b>"
      })
    "b" | "strong" ->
      Some(case fechamento {
        True -> "</b>"
        False -> "<b>"
      })
    "i" | "em" ->
      Some(case fechamento {
        True -> "</i>"
        False -> "<i>"
      })
    "u" | "ins" ->
      Some(case fechamento {
        True -> "</u>"
        False -> "<u>"
      })
    "s" | "strike" | "del" ->
      Some(case fechamento {
        True -> "</s>"
        False -> "<s>"
      })
    "code" ->
      Some(case fechamento {
        True -> "</code>"
        False -> "<code>"
      })
    "pre" ->
      Some(case fechamento {
        True -> "</pre>"
        False -> "<pre>"
      })
    "blockquote" ->
      Some(case fechamento {
        True -> "</blockquote>"
        False -> "<blockquote>"
      })
    "a" ->
      case fechamento {
        True -> Some("</a>")
        False -> href_telegram(tag)
      }
    _ -> None
  }
}

fn href_telegram(tag: String) -> Option(String) {
  let url = case href_nas_partes(string.split(tag, "\""), None) {
    Some(url) -> Some(url)
    None -> href_nas_partes(string.split(tag, "'"), None)
  }
  case url {
    Some(url) -> Some("<a href=\"" <> escapar_atributo(url) <> "\">")
    None -> None
  }
}

fn href_nas_partes(
  partes: List(String),
  anterior: Option(String),
) -> Option(String) {
  case partes {
    [] -> None
    [parte, ..resto] ->
      case anterior {
        Some(antes) -> {
          let eh_href =
            string.ends_with(string.lowercase(string.trim(antes)), "href=")
          case eh_href {
            True -> Some(parte)
            False -> href_nas_partes(resto, Some(parte))
          }
        }
        None -> href_nas_partes(resto, Some(parte))
      }
  }
}

fn escapar_atributo(texto: String) -> String {
  texto
  |> string.replace("&", "&amp;")
  |> string.replace("\"", "&quot;")
  |> string.replace("<", "&lt;")
  |> string.replace(">", "&gt;")
}

fn escapar_html(texto: String) -> String {
  texto
  |> string.replace("&", "&amp;")
  |> string.replace("<", "&lt;")
  |> string.replace(">", "&gt;")
}

pub fn mapear_emoji_telegram(emoji: String) -> String {
  case emoji {
    "⌛" | "⏳" -> "🤔"
    "🆗" -> "👍"
    // ⚠️ não está na lista de reações da Bot API: a chamada falharia e o 🤔
    // ficaria no lugar do aviso de falha.
    "⚠️" | "⚠" -> "😢"
    outro -> outro
  }
}

fn reagir_base(
  base: String,
  bot_token: String,
  chat_id: IdChat,
  message_id: String,
  emoji: String,
) -> Result(Nil, Erro) {
  use target_id <- result.try(destino(chat_id))
  let msg_id = int.parse(normalizar_id(message_id)) |> result.unwrap(0)
  let emoji_tg = mapear_emoji_telegram(emoji)
  let body =
    json.object([
      #("chat_id", json.string(target_id)),
      #("message_id", json.int(msg_id)),
      #(
        "reaction",
        json.preprocessed_array([
          json.object([
            #("type", json.string("emoji")),
            #("emoji", json.string(emoji_tg)),
          ]),
        ]),
      ),
    ])
    |> json.to_string
  // Envia reação para a Bot API do Telegram
  let res =
    post_base(
      base,
      bot_token,
      "/setMessageReaction",
      body,
      cliente_http.timeout_curto_ms,
    )
  case res {
    Ok(_) -> {
      logging.log(
        logging.Info,
        "Telegram reação enviada: chat="
          <> target_id
          <> " msg="
          <> int.to_string(msg_id)
          <> " emoji="
          <> emoji_tg,
      )
      Ok(Nil)
    }
    Error(e) -> {
      logging.log(
        logging.Warning,
        "Telegram reação falhou: chat="
          <> target_id
          <> " msg="
          <> int.to_string(msg_id)
          <> " emoji="
          <> emoji_tg
          <> " erro="
          <> erro.descricao(e),
      )
      Error(e)
    }
  }
}

fn obter_caminho_arquivo_base(
  base: String,
  bot_token: String,
  file_id: String,
) -> Result(String, Erro) {
  let body =
    json.object([#("file_id", json.string(file_id))])
    |> json.to_string
  use resp <- result.try(enviar_post_base(
    base,
    bot_token,
    "/getFile",
    body,
    cliente_http.timeout_envio_ms,
  ))
  case resp.status {
    200 -> {
      let decoder = decode.at(["result", "file_path"], decode.string)
      json.parse(resp.body, decoder)
      |> result.map_error(fn(_) {
        erro.comunicacao("resposta getFile inválida")
      })
    }
    status -> {
      logging.log(
        logging.Warning,
        "Telegram getFile status="
          <> int.to_string(status)
          <> " resp="
          <> resp.body,
      )
      Error(erro.comunicacao(
        "Telegram getFile retornou status " <> int.to_string(status),
      ))
    }
  }
}

fn post_base(
  base: String,
  bot_token: String,
  method: String,
  body: String,
  timeout_ms: Int,
) -> Result(Nil, Erro) {
  use resp <- result.try(enviar_post_base(
    base,
    bot_token,
    method,
    body,
    timeout_ms,
  ))
  checar_resposta(method, resp)
}

fn enviar_post_base(
  base: String,
  bot_token: String,
  method: String,
  body: String,
  timeout_ms: Int,
) -> Result(response.Response(String), Erro) {
  let url = base <> "/bot" <> bot_token <> method
  cliente_http.post_json(url, [], body, timeout_ms)
  |> result.map_error(fn(e) {
    case e {
      cliente_http.UrlInvalida -> erro.comunicacao("url inválida")
      cliente_http.Transporte(err) -> {
        logging.log(
          logging.Warning,
          "Telegram post "
            <> method
            <> " httpc.send falhou: "
            <> string.inspect(err),
        )
        erro.comunicacao("falha ao contatar Telegram")
      }
    }
  })
}

pub fn classificar_erro_http(status: Int, body: String) -> Erro {
  let prefixo = "Telegram retornou status " <> int.to_string(status)
  let mensagem = case
    json.parse(body, decode.at(["description"], decode.string))
  {
    Ok(desc) if desc != "" -> prefixo <> ": " <> desc
    _ -> prefixo
  }
  case status == 400 || status == 403 || status == 404 {
    True -> erro.entrega_recusada(mensagem)
    False -> erro.comunicacao(mensagem)
  }
}

fn checar_resposta(
  method: String,
  resp: response.Response(String),
) -> Result(Nil, Erro) {
  case resp.status {
    s if s >= 200 && s < 300 -> Ok(Nil)
    status -> {
      logging.log(
        logging.Warning,
        "Telegram post "
          <> method
          <> " status="
          <> int.to_string(status)
          <> " resp="
          <> resp.body,
      )
      Error(classificar_erro_http(status, resp.body))
    }
  }
}
