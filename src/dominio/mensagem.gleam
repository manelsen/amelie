import dominio/id_chat.{type IdChat}
import gleam/option.{type Option}
import gleam/string

pub type Mensagem {
  Mensagem(
    chat_id: IdChat,
    remetente: IdChat,
    message_id: Option(String),
    corpo: Conteudo,
    timestamp: Int,
    em_grupo: Bool,
    nome_grupo: Option(String),
    menciona_bot: Bool,
    legenda: Option(String),
  )
}

pub type Conteudo {
  Texto(texto: String)
  Imagem(mime: String, dados: BitArray)
  Audio(mime: String, dados: BitArray)
  Video(caminho_temp: String, mime: String)
  Documento(mime: String, dados: BitArray, nome: String)
  Sticker(mime: String, dados: BitArray)
  MidiaIndisponivel(mensagem: String)
  Comando(nome: String, args: String)
}

pub type Turno {
  TurnoUsuario(conteudo: String)
  TurnoAssistente(conteudo: String)
}

/// Bloco imutável de resumo de histórico (selado assincronamente).
pub type BlocoResumo {
  BlocoResumo(
    id: Int,
    indice_bloco: Int,
    turno_inicio_id: Int,
    turno_fim_id: Int,
    resumo: String,
    criado_em: Int,
  )
}

pub fn e_comando(msg: Mensagem) -> Bool {
  case msg.corpo {
    Comando(..) -> True
    Texto(body) ->
      case body {
        "." <> _ -> True
        _ -> False
      }
    _ -> False
  }
}

pub fn e_midia(msg: Mensagem) -> Bool {
  case msg.corpo {
    Imagem(..) | Audio(..) | Video(..) | Documento(..) | Sticker(..) -> True
    _ -> False
  }
}

/// Extrai comando iniciado por `.` ou `/` (com suporte a `@botname`) ou
/// devolve `Texto` com espaços das bordas removidos.
pub fn parsear_texto_ou_comando(raw_text: String) -> Conteudo {
  let trimmed = string.trim(raw_text)
  case trimmed {
    "/" <> rest | "." <> rest -> {
      let rest = string.trim(rest)
      let #(nome, args) = case string.split_once(rest, " ") {
        Ok(#(n, a)) -> #(n, string.trim(a))
        Error(_) -> #(rest, "")
      }
      // Remove @botname de comandos como "/start@AmelieBot"
      let nome_limpo = case string.split_once(nome, "@") {
        Ok(#(n, _)) -> n
        Error(_) -> nome
      }
      case nome_limpo {
        "" -> Texto(trimmed)
        _ -> Comando(string.lowercase(nome_limpo), args)
      }
    }
    _ -> Texto(trimmed)
  }
}
