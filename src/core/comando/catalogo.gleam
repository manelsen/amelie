//// Catálogo único de comandos reconhecidos e seus aliases.
//// Compartilhado entre `core/validacao` e `core/comando/despachante`
//// para evitar divergência entre parsing e execução.

import dominio/config.{type ModoDescricao, Curto, Longo}

pub type RecursoToggle {
  RecursoAudio
  RecursoImagem
  RecursoVideo
  RecursoDoc
  RecursoLegenda
}

pub type ComandoReconhecido {
  CmdAjuda
  CmdReset
  CmdResumo
  CmdToggle(RecursoToggle)
  CmdModo(ModoDescricao)
  CmdCego
  CmdModelo
  CmdParear
  CmdStatus
  CmdResetWhatsapp
  CmdBanir
  CmdDesbloquear
  CmdSpammers
}

/// Identifica o comando a partir do nome já normalizado (minúsculo e sem acento).
pub fn identificar(
  nome_normalizado: String,
) -> Result(ComandoReconhecido, Nil) {
  case nome_normalizado {
    "ajuda" | "start" -> Ok(CmdAjuda)
    "reset" -> Ok(CmdReset)
    "resumo" | "snapshot" | "compactar" -> Ok(CmdResumo)
    "audio" -> Ok(CmdToggle(RecursoAudio))
    "imagem" -> Ok(CmdToggle(RecursoImagem))
    "video" -> Ok(CmdToggle(RecursoVideo))
    "doc" -> Ok(CmdToggle(RecursoDoc))
    "legenda" -> Ok(CmdToggle(RecursoLegenda))
    "longo" -> Ok(CmdModo(Longo))
    "curto" -> Ok(CmdModo(Curto))
    "cego" -> Ok(CmdCego)
    "modelo" -> Ok(CmdModelo)
    "parear" | "pair" | "whatsapp" -> Ok(CmdParear)
    "status" -> Ok(CmdStatus)
    "reset_whatsapp" | "reset-whatsapp" -> Ok(CmdResetWhatsapp)
    "ban" | "banir" | "bloquear" -> Ok(CmdBanir)
    "unban" | "desbloquear" -> Ok(CmdDesbloquear)
    "spammers" | "bloqueados" -> Ok(CmdSpammers)
    _ -> Error(Nil)
  }
}
