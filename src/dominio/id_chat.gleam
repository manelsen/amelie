// Identificador de conversa ou de usuário, nos dois canais. Opaco: só nasce
// pelos construtores daqui, então o formato textual (`tg:<número>` para o
// Telegram, JID para o WhatsApp) é decifrado num lugar só. O texto aparece
// apenas nas bordas: SQLite, JSON da ponte e da Bot API, logs.

import gleam/bool
import gleam/dynamic/decode
import gleam/int
import gleam/list
import gleam/result
import gleam/string

pub opaque type IdChat {
  Telegram(numero: Int)
  Whatsapp(jid: String)
}

pub type Canal {
  CanalTelegram
  CanalWhatsapp
}

const prefixo_telegram = "tg:"

pub fn telegram(numero: Int) -> IdChat {
  Telegram(numero)
}

/// JID do WhatsApp (`usuario@servidor`, com ou sem agente/dispositivo).
/// Recusa texto sem servidor e texto que imite um ID do Telegram.
pub fn whatsapp(jid: String) -> Result(IdChat, Nil) {
  use <- bool.guard(string.starts_with(jid, prefixo_telegram), Error(Nil))
  case string.split_once(jid, "@") {
    Ok(#(usuario, servidor)) if usuario != "" && servidor != "" ->
      Ok(Whatsapp(jid))
    _ -> Error(Nil)
  }
}

/// Lê a forma textual produzida por `para_texto`.
pub fn de_texto(texto: String) -> Result(IdChat, Nil) {
  case texto {
    "tg:" <> numero -> int.parse(numero) |> result.map(Telegram)
    _ -> whatsapp(texto)
  }
}

pub fn para_texto(id: IdChat) -> String {
  case id {
    Telegram(numero) -> prefixo_telegram <> int.to_string(numero)
    Whatsapp(jid) -> jid
  }
}

pub fn canal(id: IdChat) -> Canal {
  case id {
    Telegram(_) -> CanalTelegram
    Whatsapp(_) -> CanalWhatsapp
  }
}

/// Número do chat na Bot API; erro para IDs do WhatsApp.
pub fn numero_telegram(id: IdChat) -> Result(Int, Nil) {
  case id {
    Telegram(numero) -> Ok(numero)
    Whatsapp(_) -> Error(Nil)
  }
}

/// Se o texto digitado (por exemplo, pelo admin no `.unban`) aponta para
/// este ID: a forma textual completa ou só o número, com ou sem pontuação.
pub fn corresponde(id: IdChat, texto: String) -> Bool {
  let texto = string.trim(texto)
  let digitos = apenas_digitos(texto)
  texto == para_texto(id)
  || { digitos != "" && digitos == apenas_digitos(numero(id)) }
}

/// Se dois textos de alvo (ex.: `/ban` e `/unban`) apontam para o mesmo
/// identificador: texto exato ou os mesmos dígitos não vazios.
pub fn alvos_equivalentes(a: String, b: String) -> Bool {
  let a = string.trim(a)
  let b = string.trim(b)
  let da = apenas_digitos(a)
  let db = apenas_digitos(b)
  { a != "" && a == b } || { da != "" && da == db }
}

/// Forma legível do ID para painéis e alertas (telefone formatado, LID,
/// grupo ou número do Telegram).
pub fn formatar_legivel(id: IdChat) -> String {
  case id {
    Telegram(numero) -> "Telegram: " <> int.to_string(numero)
    Whatsapp(jid) -> {
      let #(usuario, servidor) = separar_jid(jid)
      case servidor {
        "lid" -> "LID: " <> usuario
        "g.us" -> "Grupo: " <> usuario
        _ -> formatar_numero_telefone(usuario)
      }
    }
  }
}

pub fn formatar_numero_telefone(numero: String) -> String {
  let digitos = apenas_digitos(numero)
  let len = string.length(digitos)
  case string.starts_with(digitos, "55") {
    True ->
      case len {
        // Celular padrão: 55 + DDD (2) + 9 dígitos = 13 dígitos
        13 ->
          "+55 ("
          <> string.slice(digitos, 2, 2)
          <> ") "
          <> string.slice(digitos, 4, 5)
          <> "-"
          <> string.slice(digitos, 9, 4)
        // Fixo ou antigo: 55 + DDD (2) + 8 dígitos = 12 dígitos
        12 ->
          "+55 ("
          <> string.slice(digitos, 2, 2)
          <> ") "
          <> string.slice(digitos, 4, 4)
          <> "-"
          <> string.slice(digitos, 8, 4)
        _ -> "+" <> digitos
      }
    False ->
      case len > 0 {
        True -> "+" <> digitos
        False -> numero
      }
  }
}

pub fn apenas_digitos(texto: String) -> String {
  texto
  |> string.to_graphemes
  |> list.filter(fn(g) { string.contains("0123456789", g) })
  |> string.concat
}

/// Mascara um IdChat para log mantendo 4 dígitos nas pontas quando possível.
pub fn mascarar(id: IdChat) -> String {
  case id {
    Telegram(numero) -> prefixo_telegram <> mascarar_jid(int.to_string(numero))
    Whatsapp(jid) -> mascarar_jid(jid)
  }
}

/// Mascara qualquer identificador textual (telefone, JID, grupo ou `tg:`).
pub fn mascarar_texto(id: String) -> String {
  case string.starts_with(id, prefixo_telegram) {
    True -> prefixo_telegram <> mascarar_jid(string.drop_start(id, 3))
    False -> mascarar_jid(id)
  }
}

fn separar_jid(jid: String) -> #(String, String) {
  let #(usuario_com_dev, servidor) = case string.split_once(jid, "@") {
    Ok(#(u, s)) -> #(u, s)
    Error(Nil) -> #(jid, "")
  }
  let usuario = case string.split_once(usuario_com_dev, ":") {
    Ok(#(u, _dev)) -> u
    Error(Nil) -> usuario_com_dev
  }
  #(usuario, servidor)
}

/// Número do usuário: o do Telegram ou a parte do JID antes do agente,
/// do dispositivo e do servidor.
fn numero(id: IdChat) -> String {
  case id {
    Telegram(numero) -> int.to_string(numero)
    Whatsapp(jid) -> separar_jid(jid).0
  }
}

fn mascarar_jid(id: String) -> String {
  let #(local, sufixo_servidor) = case string.split_once(id, "@") {
    Ok(#(local, servidor)) -> #(local, "@" <> servidor)
    Error(Nil) -> #(id, "")
  }
  let #(usuario, resto) =
    local
    |> string.to_graphemes
    |> list.split_while(fn(g) { g != "." && g != ":" })
  let usuario = string.concat(usuario)
  let resto = mascarar_resto(string.concat(resto))
  let tamanho = string.length(usuario)
  let mascarado = case tamanho > 8 {
    True ->
      string.slice(usuario, 0, 4)
      <> "****"
      <> string.slice(usuario, tamanho - 4, 4)
    False -> "****"
  }
  mascarado <> resto <> sufixo_servidor
}

/// Sufixo de agente/dispositivo (`:12`, `.0:12`) é curto e fica visível. Qualquer
/// outra coisa depois do separador (texto de exibição como "Telegram: 987654321")
/// é mascarada, para nunca devolver um identificador inteiro.
fn mascarar_resto(resto: String) -> String {
  let sem_separador = string.drop_start(resto, 1)
  let curto =
    string.length(resto) <= 6
    && list.all(string.to_graphemes(resto), fn(g) {
      string.contains(".:0123456789", g)
    })
  case resto, curto {
    "", _ -> ""
    _, True -> resto
    _, False ->
      string.slice(resto, 0, 1) <> mascarar_jid(string.trim(sem_separador))
  }
}

/// Decodifica a forma textual vinda do SQLite ou de JSON.
pub fn decoder() -> decode.Decoder(IdChat) {
  use texto <- decode.then(decode.string)
  case de_texto(texto) {
    Ok(id) -> decode.success(id)
    Error(Nil) -> decode.failure(Telegram(0), "IdChat")
  }
}
