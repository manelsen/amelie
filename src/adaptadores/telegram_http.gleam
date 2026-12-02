// Adaptador HTTP para a Telegram Bot API.
// Implementa MensageiroPorta e TelegramPorta chamando api.telegram.org.

import adaptadores/telegram_webhook
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/texto_partes
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/httpc
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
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
  MensageiroPorta(
    enviar: fn(chat_id, texto) { enviar_mensagem(bot_token, chat_id, texto) },
    enviar_citando: fn(chat_id, quoted_id, _quoted_sender, texto) {
      enviar_citando(bot_token, chat_id, quoted_id, texto)
    },
    reagir: fn(chat_id, message_id, _sender, emoji) {
      reagir(bot_token, chat_id, message_id, emoji)
    },
  )
}

pub fn criar_api(bot_token: String) -> TelegramPorta {
  TelegramPorta(
    obter_updates: fn(offset) { obter_updates(bot_token, offset) },
    sinalizar: fn(chat_id, acao) {
      enviar_acao_chat(bot_token, chat_id, nome_acao(acao))
    },
    baixar_arquivo: fn(file_id) { baixar_arquivo(bot_token, file_id) },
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
  let url =
    base_url
    <> "/bot"
    <> bot_token
    <> "/getUpdates?timeout=25&offset="
    <> int.to_string(offset)
  case request.to(url) {
    Error(_) -> FalhaPolling(aviso: None, esperar_ms: 2000)
    Ok(req) ->
      case httpc.send(request.set_method(req, http.Get)) {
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
  // 1. Chama getFile para obter file_path
  use file_path <- result.try(obter_caminho_arquivo(bot_token, file_id))
  // 2. Baixa o arquivo
  let url = base_url <> "/file/bot" <> bot_token <> "/" <> file_path
  use req <- result.try(
    request.to(url)
    |> result.map_error(fn(_) { erro.ErroComunicacao("url inválida") }),
  )
  let req = request.set_body(req, <<>>)
  use resp <- result.try(
    httpc.send_bits(req)
    |> result.map_error(fn(_) {
      erro.ErroComunicacao("falha ao baixar arquivo do Telegram")
    }),
  )
  case resp.status {
    200 -> Ok(resp.body)
    status ->
      Error(erro.ErroComunicacao(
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
  |> result.replace_error(erro.ErroComunicacao(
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
  use target_id <- result.try(destino(chat_id))
  let body =
    json.object([
      #("chat_id", json.string(target_id)),
      #("action", json.string(action)),
    ])
    |> json.to_string
  post(bot_token, "/sendChatAction", body)
}

pub fn enviar_mensagem(
  bot_token: String,
  chat_id: IdChat,
  texto: String,
) -> Result(Nil, Erro) {
  use target_id <- result.try(destino(chat_id))
  enviar_em_partes(bot_token, target_id, texto, [])
}

fn enviar_citando(
  bot_token: String,
  chat_id: IdChat,
  quoted_id: String,
  texto: String,
) -> Result(Nil, Erro) {
  use target_id <- result.try(destino(chat_id))
  let reply_id = int.parse(normalizar_id(quoted_id)) |> result.unwrap(0)
  enviar_em_partes(bot_token, target_id, texto, [
    #("reply_to_message_id", json.int(reply_id)),
  ])
}

/// O Telegram recusa mensagens acima de 4096 caracteres. A resposta longa
/// sai em partes; só a primeira cita a mensagem original.
fn enviar_em_partes(
  bot_token: String,
  target_id: String,
  texto: String,
  extras_primeira: List(#(String, json.Json)),
) -> Result(Nil, Erro) {
  texto_partes.dividir(texto, texto_partes.limite_telegram)
  |> enviar_partes(
    fn(parte, i) {
      enviar_texto(
        bot_token,
        campos_parte(target_id, parte, i, extras_primeira),
      )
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
          erro.ErroComunicacao(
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

/// Corpo de `sendMessage`. Com `markdown`, acrescenta `parse_mode`.
pub fn corpo_mensagem(
  campos: List(#(String, json.Json)),
  markdown: Bool,
) -> String {
  case markdown {
    True -> list.append(campos, [#("parse_mode", json.string("Markdown"))])
    False -> campos
  }
  |> json.object
  |> json.to_string
}

/// Envia com Markdown. Se o Telegram recusar (400, em geral Markdown
/// inválido), reenvia os mesmos campos sem `parse_mode`.
fn enviar_texto(
  bot_token: String,
  campos: List(#(String, json.Json)),
) -> Result(Nil, Erro) {
  use resp <- result.try(enviar_post(
    bot_token,
    "/sendMessage",
    corpo_mensagem(campos, True),
  ))
  case resp.status {
    400 -> {
      logging.log(
        logging.Info,
        "Telegram recusou Markdown; reenviando sem formatação: " <> resp.body,
      )
      post(bot_token, "/sendMessage", corpo_mensagem(campos, False))
    }
    _ -> checar_resposta("/sendMessage", resp)
  }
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

fn reagir(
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
  let res = post(bot_token, "/setMessageReaction", body)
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

fn obter_caminho_arquivo(
  bot_token: String,
  file_id: String,
) -> Result(String, Erro) {
  let body =
    json.object([#("file_id", json.string(file_id))])
    |> json.to_string
  let url = base_url <> "/bot" <> bot_token <> "/getFile"
  use req <- result.try(
    request.to(url)
    |> result.map_error(fn(_) { erro.ErroComunicacao("url inválida") }),
  )
  let req =
    req
    |> request.set_method(http.Post)
    |> request.set_header("content-type", "application/json")
    |> request.set_body(body)
  use resp <- result.try(
    httpc.send(req)
    |> result.map_error(fn(e) {
      logging.log(
        logging.Warning,
        "Telegram getFile httpc.send falhou: " <> string.inspect(e),
      )
      erro.ErroComunicacao("falha ao contatar Telegram (getFile)")
    }),
  )
  case resp.status {
    200 -> {
      let decoder = decode.at(["result", "file_path"], decode.string)
      json.parse(resp.body, decoder)
      |> result.map_error(fn(_) {
        erro.ErroComunicacao("resposta getFile inválida")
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
      Error(erro.ErroComunicacao(
        "Telegram getFile retornou status " <> int.to_string(status),
      ))
    }
  }
}

fn post(bot_token: String, method: String, body: String) -> Result(Nil, Erro) {
  use resp <- result.try(enviar_post(bot_token, method, body))
  checar_resposta(method, resp)
}

fn enviar_post(
  bot_token: String,
  method: String,
  body: String,
) -> Result(response.Response(String), Erro) {
  let url = base_url <> "/bot" <> bot_token <> method
  use req <- result.try(
    request.to(url)
    |> result.map_error(fn(_) { erro.ErroComunicacao("url inválida") }),
  )
  req
  |> request.set_method(http.Post)
  |> request.set_header("content-type", "application/json")
  |> request.set_body(body)
  |> httpc.send
  |> result.map_error(fn(e) {
    logging.log(
      logging.Warning,
      "Telegram post " <> method <> " httpc.send falhou: " <> string.inspect(e),
    )
    erro.ErroComunicacao("falha ao contatar Telegram")
  })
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
      Error(erro.ErroComunicacao(
        "Telegram retornou status " <> int.to_string(status),
      ))
    }
  }
}
