// Privacidade em log. Puro — não faz IO.

import dominio/id_chat.{type IdChat}

/// Mascara o identificador de um usuário para log: telefone, JID do WhatsApp
/// (com ou sem agente/dispositivo), ID de grupo ou ID do Telegram (`tg:`).
/// Mantém os 4 primeiros e os 4 últimos caracteres do usuário e o servidor,
/// para correlacionar linhas de log sem expor o identificador inteiro.
pub fn mascarar_id(id: String) -> String {
  id_chat.mascarar_texto(id)
}

/// Mascara a forma textual de um IdChat.
pub fn mascarar(id: IdChat) -> String {
  id_chat.mascarar(id)
}
