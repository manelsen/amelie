//// Recusa de conteúdo impróprio (nudez, conteúdo sexual). Puro.
////
//// Uma recusa vem do filtro do provedor (`safetySettings` do Gemini) ou da
//// regra do prompt. Nos dois casos o pedido acaba ali: sem nova tentativa,
//// sem outro modelo, sem outro provedor, e o usuário recebe só
//// `mensagem_usuario`.

import dominio/erro.{type Erro}
import gleam/regexp
import gleam/string

/// O que o usuário recebe quando a mídia é recusada. Fixa e curta: não diz
/// o que foi visto nem por quê.
pub const mensagem_usuario = "Desculpe, não posso descrever este conteúdo."

/// Frase que o modelo devolve, e só ela, quando a mídia tem nudez ou
/// conteúdo sexual. Nunca chega ao usuário: `verificar` a troca pela recusa.
pub const frase_recusa =
  "Não posso descrever esta mídia porque ela contém nudez ou conteúdo sexual."

/// Troca a resposta que traz a frase de recusa por `ErroConteudoRecusado`,
/// venha ela de qualquer provedor. Compara só letras e números, sem caixa:
/// delimitadores, markdown, aspas, quebras de linha e pontuação em volta
/// não salvam a resposta.
pub fn verificar(texto: String) -> Result(String, Erro) {
  case string.contains(normalizar(texto), normalizar(frase_recusa)) {
    True -> Error(erro.conteudo_recusado("frase de recusa"))
    False -> Ok(texto)
  }
}

fn normalizar(texto: String) -> String {
  let assert Ok(re) = regexp.from_string("[^\\p{L}\\p{N}]+")
  texto
  |> string.lowercase
  |> regexp.replace(each: re, with: " ")
  |> string.trim
}
