//// Recusa de conteúdo impróprio (nudez, conteúdo sexual). Puro.
////
//// Uma recusa vem do filtro do provedor (`safetySettings` do Gemini) ou da
//// regra do prompt. Nos dois casos o pedido acaba ali: sem nova tentativa,
//// sem outro modelo, sem outro provedor, e o usuário recebe só
//// `mensagem_usuario`.

/// O que o usuário recebe quando a mídia é recusada. Fixa e curta: não diz
/// o que foi visto nem por quê.
pub const mensagem_usuario = "Desculpe, não posso descrever este conteúdo."
