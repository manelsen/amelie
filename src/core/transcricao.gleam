//// Limpeza pura de transcrições produzidas pela IA.

import gleam/list
import gleam/regexp
import gleam/string

/// Remove timestamps `MM:SS`, `HH:MM:SS` ou `[MM:SS]` preservando quebras de
/// parágrafo e colapsando três ou mais quebras em no máximo duas.
pub fn limpar_timestamps(texto: String) -> String {
  let assert Ok(re_ts) =
    regexp.from_string("[ \\t]*\\[?\\d{1,2}:\\d{2}(?::\\d{2})?\\]?[ \\t]*")
  let assert Ok(re_espacos) = regexp.from_string(" {2,}")
  let assert Ok(re_quebras) = regexp.from_string("\\n{3,}")

  texto
  |> string.split("\n")
  |> list.map(fn(linha) {
    linha
    |> regexp.replace(each: re_ts, with: " ")
    |> regexp.replace(each: re_espacos, with: " ")
    |> string.trim
  })
  |> string.join("\n")
  |> regexp.replace(each: re_quebras, with: "\n\n")
  |> string.trim
}
