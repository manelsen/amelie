//// Conversão pura de Markdown simples e HTML para o subconjunto HTML da Bot API
//// do Telegram, mais mapeamento de emojis suportados em reações.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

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

/// Converte emojis internos para os aceitos em reações na Bot API do Telegram.
pub fn mapear_emoji(emoji: String) -> String {
  case emoji {
    "⌛" | "⏳" -> "🤔"
    "🆗" -> "👍"
    // ⚠️ não está na lista de reações da Bot API: a chamada falharia e o 🤔
    // ficaria no lugar do aviso de falha.
    "⚠️" | "⚠" -> "😢"
    outro -> outro
  }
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
          let texto_negrito = "<b>" <> escapar_html(conteudo) <> "</b>"
          html_loop(depois, "*", [texto_negrito, ..acc])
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
