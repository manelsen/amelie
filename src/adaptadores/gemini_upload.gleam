//// Upload multipart para a Gemini File API isolado em um único adaptador.
//// Monta headers e corpo em Gleam puro com boundary aleatório via `gleam/crypto`.

import gleam/bit_array
import gleam/crypto
import gleam/list
import gleam/result
import gleam/string
import simplifile

pub const url_upload_padrao =
  "https://generativelanguage.googleapis.com/upload/v1beta/files"

/// Normaliza (sem parâmetros, minúsculas) e aceita só MIME no formato
/// tipo/subtipo com caracteres de token. Qualquer outra coisa vira
/// `application/octet-stream`. Mesma regra de `sanitizeMime` na ponte Go.
pub fn normalizar_mime_seguro(bruto: String) -> String {
  let base = case string.split_once(bruto, ";") {
    Ok(#(antes, _)) -> antes
    Error(Nil) -> bruto
  }
  let mime = base |> string.trim |> string.lowercase
  case string.byte_size(mime) <= 127, string.split_once(mime, "/") {
    True, Ok(#(tipo, subtipo)) ->
      case token_mime_valido(tipo) && token_mime_valido(subtipo) {
        True -> mime
        False -> "application/octet-stream"
      }
    _, _ -> "application/octet-stream"
  }
}

fn token_mime_valido(parte: String) -> Bool {
  case string.to_graphemes(parte) {
    [] -> False
    [primeiro, ..] as grafemas ->
      caractere_alfanum(primeiro)
      && list.all(grafemas, fn(g) {
        caractere_alfanum(g) || g == "." || g == "+" || g == "-"
      })
  }
}

fn caractere_alfanum(g: String) -> Bool {
  string.contains("abcdefghijklmnopqrstuvwxyz0123456789", g)
}

pub fn gerar_boundary() -> String {
  let aleatorio =
    crypto.strong_random_bytes(16)
    |> bit_array.base16_encode
    |> string.lowercase
  "amelie_" <> aleatorio
}

pub fn montar_corpo_multipart(
  dados: BitArray,
  mime_bruto: String,
  boundary: String,
) -> #(String, BitArray) {
  let mime = normalizar_mime_seguro(mime_bruto)
  let meta_json = "{\"file\":{\"mimeType\":\"" <> mime <> "\"}}"
  let content_type = "multipart/related; boundary=" <> boundary
  let corpo =
    bit_array.concat([
      <<"--", boundary:utf8, "\r\n">>,
      <<"Content-Type: application/json; charset=utf-8\r\n\r\n">>,
      <<meta_json:utf8>>,
      <<"\r\n--", boundary:utf8, "\r\n">>,
      <<"Content-Type: ", mime:utf8, "\r\n\r\n">>,
      dados,
      <<"\r\n--", boundary:utf8, "--\r\n">>,
    ])
  #(content_type, corpo)
}

pub fn enviar_bytes(
  url: String,
  api_key: String,
  dados: BitArray,
  mime: String,
) -> Result(String, String) {
  let #(content_type, corpo) =
    montar_corpo_multipart(dados, mime, gerar_boundary())
  post_multipart_ffi(url, api_key, content_type, corpo)
}

pub fn enviar_arquivo(
  url: String,
  api_key: String,
  caminho: String,
  mime: String,
) -> Result(String, String) {
  use dados <- result.try(
    simplifile.read_bits(caminho)
    |> result.map_error(fn(err) { err |> simplifile.describe_error }),
  )
  enviar_bytes(url, api_key, dados, mime)
}

@external(erlang, "amelie_ffi", "post_multipart_gemini")
fn post_multipart_ffi(
  url: String,
  api_key: String,
  content_type: String,
  body: BitArray,
) -> Result(String, String)
