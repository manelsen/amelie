// dominio/video_contexto.gleam
// Representa o contexto temporário de um vídeo processado recentemente,
// permitindo perguntas de acompanhamento (follow-up) via Gemini File API.
import dominio/id_chat.{type IdChat}

/// Tempo máximo (em segundos) em que o vídeo salvo continua válido para follow-up.
pub const validade_segundos = 1800

pub type VideoContexto {
  VideoContexto(
    chat_id: IdChat,
    uri: String,
    perguntas_restantes: Int,
    criado_em: Int,
  )
}
