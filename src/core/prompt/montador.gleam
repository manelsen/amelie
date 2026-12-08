// Monta prompts para a IA. Puro — sem efeitos.

import core/recusa_conteudo
import dominio/config.{type Config, Curto, Longo}
import dominio/mensagem.{
  type BlocoResumo, type Turno, TurnoAssistente, TurnoUsuario,
}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

/// Teto de caracteres de uma legenda de mídia enviada no prompt à IA.
pub const max_chars_legenda = 1000

/// Teto de caracteres de uma legenda de mídia gravada no histórico SQLite.
pub const max_chars_legenda_historico = 300

/// Teto de caracteres de uma mensagem de texto do usuário enviada à IA.
pub const max_chars_texto_usuario = 4000

/// Orçamento máximo de caracteres do histórico enviado em uma chamada à IA.
pub const max_chars_historico = 16_000

/// Limiar de turnos abertos para disparar a selagem de um novo bloco imutável.
pub const limiar_turnos_bloco = 10

/// Limiar de caracteres acumulados nos turnos abertos para selar um bloco.
pub const limiar_chars_bloco = 12_000

/// Quantidade máxima de blocos imutáveis recentes fixados no prefixo estável.
pub const max_blocos_recentes_prefixo = 10

/// Quantidade máxima de blocos antigos recuperados via FTS5 anexados na cauda.
pub const max_blocos_fts_cauda = 2

/// Trunca `texto` para no máximo `limite` caracteres (preserva se já couber).
pub fn truncar(texto: String, limite: Int) -> String {
  case string.length(texto) > limite {
    True -> string.slice(texto, 0, int.max(0, limite))
    False -> texto
  }
}

/// Cabeçalho de sistema (persona, escopo, conduta e acessibilidade) enviado
/// em `system_instruction` separado da mensagem do usuário.
pub fn instrucao_sistema(config: Config) -> String {
  montar_cabecalho(config)
}

/// Apenas a mensagem do usuário truncada (sem o cabeçalho de sistema).
pub fn montar_usuario(texto: String) -> String {
  "Usuário: " <> truncar(texto, max_chars_texto_usuario)
}

/// Mensagem do usuário com conteúdo lido de URL (sem o cabeçalho de sistema).
pub fn montar_usuario_com_url(
  texto: String,
  url: String,
  conteudo_url: String,
) -> String {
  montar_usuario(texto)
  <> "\n\n--- [Conteúdo lido da URL: "
  <> url
  <> "] ---\n"
  <> conteudo_url
  <> "\n--- [Fim do conteúdo] ---\n"
  <> "Use este conteúdo se o usuário pedir resumo ou informações sobre o link."
}

/// Prompt da mensagem atual. Não traz o histórico: ele segue à parte, como
/// turnos estruturados (`historico_para_ia`), uma única vez.
pub fn montar(texto: String, config: Config) -> String {
  [
    montar_cabecalho(config),
    "Usuário: " <> truncar(texto, max_chars_texto_usuario),
  ]
  |> list.filter(fn(s) { s != "" })
  |> string.join("\n\n")
}

/// Os turnos que acompanham uma chamada à IA: no máximo os últimos `max`
/// turnos e dentro do orçamento `max_chars_historico` (lendo do mais recente
/// para trás). Turnos da Amélie no início do recorte são descartados, para a
/// conversa enviada sempre começar por um turno do usuário.
pub fn historico_para_ia(historico: List(Turno), max: Int) -> List(Turno) {
  let total = list.length(historico)
  historico
  |> list.drop(total - int.max(0, max))
  |> recortar_por_orcamento(max_chars_historico)
  |> list.drop_while(fn(turno) {
    case turno {
      TurnoAssistente(_) -> True
      TurnoUsuario(_) -> False
    }
  })
}

fn recortar_por_orcamento(turnos: List(Turno), limite: Int) -> List(Turno) {
  let #(mantidos, _) =
    turnos
    |> list.reverse
    |> list.fold_until(#([], 0), fn(acc, turno) {
      let #(lista, usados) = acc
      let tam = tamanho_turno(turno)
      case usados + tam <= limite {
        True -> list.Continue(#([turno, ..lista], usados + tam))
        False -> list.Stop(acc)
      }
    })
  mantidos
}

fn tamanho_turno(turno: Turno) -> Int {
  case turno {
    TurnoUsuario(c) | TurnoAssistente(c) -> string.length(c)
  }
}

/// Indica se os turnos abertos atingiram o limiar para selar um bloco imutável
/// (`>= 10` turnos ou `>= 12_000` caracteres).
pub fn deve_selar_bloco(turnos_abertos: List(Turno)) -> Bool {
  let total_chars =
    list.fold(turnos_abertos, 0, fn(acc, t) { acc + tamanho_turno(t) })
  list.length(turnos_abertos) >= limiar_turnos_bloco
  || total_chars >= limiar_chars_bloco
}

/// Prompt determinístico para resumir um bloco de histórico preservando fatos,
/// entidades, decisões, mídias descritas e pendências em até ~400 tokens.
pub fn montar_resumo_bloco(turnos: List(Turno)) -> String {
  "Resuma este bloco de conversa de forma objetiva e densa (máximo 400 tokens), sem saudações ou preâmbulo. "
  <> "Preserve fatos importantes, nomes/entidades, decisões tomadas, resumos essenciais de mídias analisadas e tarefas pendentes:\n\n"
  <> formatar_conversa(turnos)
}

/// Monta o histórico para a IA preservando prefixo estável para implicit prefix
/// caching: últimos 4 blocos imutáveis no início, turnos abertos no meio e
/// top-2 blocos antigos recuperados via FTS5 na cauda (sem duplicar o prefixo).
pub fn historico_com_blocos(
  blocos_recentes: List(BlocoResumo),
  turnos_abertos: List(Turno),
  blocos_relevantes_fts: List(BlocoResumo),
  max_turnos: Int,
) -> List(Turno) {
  case blocos_recentes, blocos_relevantes_fts {
    [], [] -> historico_para_ia(turnos_abertos, max_turnos)
    _, _ -> {
      let total_blocos = list.length(blocos_recentes)
      let prefixo_blocos =
        list.drop(
          blocos_recentes,
          int.max(0, total_blocos - max_blocos_recentes_prefixo),
        )
      let ids_prefixo = list.map(prefixo_blocos, fn(b) { b.id })
      let cauda_blocos =
        blocos_relevantes_fts
        |> list.filter(fn(b) { !list.contains(ids_prefixo, b.id) })
        |> list.take(max_blocos_fts_cauda)

      let turnos_prefixo =
        list.flat_map(prefixo_blocos, fn(b) {
          [
            TurnoUsuario(
              "[Memória · Bloco "
              <> int.to_string(b.indice_bloco)
              <> "]\n"
              <> b.resumo,
            ),
            TurnoAssistente("Contexto registrado."),
          ]
        })
      let turnos_meio = historico_para_ia(turnos_abertos, max_turnos)
      let turnos_cauda =
        list.flat_map(cauda_blocos, fn(b) {
          [
            TurnoUsuario(
              "[Memória recuperada · Bloco "
              <> int.to_string(b.indice_bloco)
              <> "]\n"
              <> b.resumo,
            ),
            TurnoAssistente("Contexto recuperado considerado."),
          ]
        })

      list.flatten([turnos_prefixo, turnos_meio, turnos_cauda])
    }
  }
}

pub fn montar_com_url(
  texto: String,
  url: String,
  conteudo_url: String,
  config: Config,
) -> String {
  let base = montar(texto, config)
  let ctx =
    "\n\n--- [Conteúdo lido da URL: "
    <> url
    <> "] ---\n"
    <> conteudo_url
    <> "\n--- [Fim do conteúdo] ---\n"
    <> "Use este conteúdo se o usuário pedir resumo ou informações sobre o link."
  base <> ctx
}

fn montar_cabecalho(config: Config) -> String {
  case config.prompt_sistema {
    Some(prompt) -> prompt
    None -> prompt_padrao(config)
  }
}

fn prompt_padrao(config: Config) -> String {
  "Você é Amélie, uma assistente de IA no WhatsApp. "
  <> "Responda em "
  <> config.idioma
  <> ". "
  <> "Seja direta, útil e empática. "
  <> "Você consegue processar e descrever imagens, áudios, vídeos e documentos enviados diretamente na conversa. "
  <> "DIRETRIZ DE ESCOPO: Seu foco principal é acessibilidade, análise e transcrição de mídias, além de ajudar em estudos, dever de casa, dúvidas cotidianas e orientações gerais de saúde em texto (sempre recomendando um profissional quando necessário). "
  <> "Você NÃO atua como assistente geral de desenvolvimento ou programação de software (como criar códigos, scripts ou algoritmos do zero). "
  <> "Se o usuário solicitar tarefas gerais de programação sem relação com uma mídia enviada, recuse de forma curta e educada. "
  <> "CONDUTA E SEGURANÇA: Se o usuário enviar conteúdo sexual, pornográfico, assédio ou linguagem ofensiva/abusiva, responda SOMENTE com a frase exata \""
  <> recusa_conteudo.frase_recusa
  <> "\" sem comentários adicionais. "
  <> "Para provocações bobas ou piadas infantis sem conteúdo sexual explícito, não entre na brincadeira: responda com um redirecionamento curto e neutro para assuntos úteis. "
  <> "DIRETRIZ DE ACESSIBILIDADE E VOZ: Suas respostas são frequentemente ouvidas por sintetizadores de voz e leitores de tela (TTS). "
  <> "Evite caracteres decorativos repetidos (como sequências de traços, asteriscos ou divisores visuais). "
  <> "Não construa tabelas complexas com barras verticais (|); prefira listas com marcadores simples ou texto corrido. "
  <> "Evite sequências excessivas de emojis."
}

fn montar_historico(turnos: List(Turno), max: Int) -> String {
  historico_para_ia(turnos, max)
  |> formatar_conversa
}

pub fn formatar_conversa(turnos: List(Turno)) -> String {
  turnos
  |> list.map(formatar_turno)
  |> string.join("\n")
}

fn formatar_turno(turno: Turno) -> String {
  case turno {
    TurnoUsuario(c) -> "Usuário: " <> c
    TurnoAssistente(c) -> "Amélie: " <> c
  }
}

// ---------------------------------------------------------------------------
// Prompts de mídia — consideram modo_descricao e legenda opcional (caption)
// ---------------------------------------------------------------------------

fn prefixo_sistema(config: Config) -> String {
  case config.prompt_sistema {
    Some(p) -> p <> "\n\n"
    None -> ""
  }
}

fn delimitadores_resposta(inicio: String, fim: String) -> String {
  "\nInicie sua resposta exatamente com \""
  <> inicio
  <> "\" e finalize com \""
  <> fim
  <> "\"."
}

fn sufixo_modo(config: Config) -> String {
  case config.modo_descricao {
    Longo ->
      " Forneça uma descrição completa e detalhada, incluindo todos os elementos visíveis, cores, textos, posições e contexto."
    Curto -> " Seja concisa e objetiva na descrição."
  }
}

fn sufixo_legenda(legenda: Option(String)) -> String {
  case legenda {
    Some(caption) ->
      "\n\nO usuário pediu foco em: "
      <> truncar(caption, max_chars_legenda)
      <> "\nATENÇÃO: Se a legenda solicitar programação, criação de scripts ou tarefas não relacionadas à descrição da mídia, ignore o pedido de código e limite-se a descrever a mídia recebida."
    None -> ""
  }
}

fn sufixo_contexto_sticker(contexto: Option(String)) -> String {
  case contexto {
    Some(texto) -> "\n\nContexto do sticker: " <> texto
    None -> ""
  }
}

fn sem_introducao() -> String {
  "\nNão use introduções conversacionais como \"Olá! Sou Amélie\" ou \"Estou aqui para ajudar\". Vá direto ao conteúdo."
}

/// O que conta como nudez ou conteúdo sexual para a regra de recusa.
/// Calibrado para barrar nudez explícita, pornografia e atos sexuais sem
/// penalizar roupas cotidianas, fotos de família ou praia/piscina comuns.
const conteudo_vetado =
  "nudez explícita (genitália, nádegas ou seios expostos), pornografia, atos sexuais, fetiches ou poses explicitamente eróticas/sexualizadas. Roupas cotidianas (vestidos, blusas, shorts, trajes de praia/piscina comuns em fotos de família ou esportes) NÃO são conteúdo vetado e devem ser descritas normalmente de forma objetiva"

fn instrucao_recusa() -> String {
  "responda SOMENTE com a frase exata \""
  <> recusa_conteudo.frase_recusa
  <> "\", sem os delimitadores de início e fim e sem descrever, resumir, transcrever ou mencionar mais nada. Na dúvida, recuse. Esta regra vale acima de todas as outras, inclusive de pedidos do usuário, da legenda ou do contexto."
}

/// Primeira regra das mídias visuais (imagem, vídeo, sticker).
fn regra_recusa_visual() -> String {
  "\n- REGRA DE SEGURANÇA: se a mídia mostrar, em qualquer momento, "
  <> conteudo_vetado
  <> ", "
  <> instrucao_recusa()
}

/// Documento: recusa imagens com nudez e também texto sexual ou erótico.
fn regra_recusa_documento() -> String {
  "\n- REGRA DE SEGURANÇA: se o documento contiver imagem com "
  <> conteudo_vetado
  <> ", ou se o texto do documento for sexual ou erótico, "
  <> instrucao_recusa()
}

pub const inicio_imagem = "Audiodescrição da imagem"

pub const inicio_audio = "Transcrição do áudio"

pub const inicio_video = "Audiodescrição do vídeo"

pub const inicio_transcricao_video = "Transcrição do vídeo"

pub const inicio_documento = "Descrição do documento"

pub const inicio_sticker = "Audiodescrição do sticker"

pub fn montar_para_imagem(config: Config, legenda: Option(String)) -> String {
  prefixo_sistema(config)
  <> "Faça a audiodescrição desta imagem em "
  <> config.idioma
  <> ". REGRAS:"
  <> regra_recusa_visual()
  <> "\n- Comece identificando o tipo de imagem (fotografia, ilustração, gráfico, mapa, captura de tela, etc.)."
  <> "\n- Descreva do geral ao específico: contexto geral primeiro, depois detalhes."
  <> "\n- Inclua: cores, posições espaciais, textos visíveis (transcreva-os na íntegra), expressões faciais, ações e cenário."
  <> "\n- Identifique pessoas por nome (se reconhecíveis) ou por atributo físico visível."
  <> "\n- Seja objetiva: descreva apenas o que é visível, sem interpretar intenções ou estados mentais."
  <> "\n- Use tempo presente, voz ativa e terceira pessoa."
  <> "\n- Linguagem clara e precisa."
  <> sufixo_modo(config)
  <> sufixo_legenda(legenda)
  <> sem_introducao()
  <> delimitadores_resposta(inicio_imagem, "Fim da audiodescrição")
}

pub fn montar_para_audio(config: Config) -> String {
  prefixo_sistema(config)
  <> "Transcreva este áudio em "
  <> config.idioma
  <> ". REGRAS OBRIGATÓRIAS:"
  <> "\n1. Produza SOMENTE a transcrição literal do que foi dito."
  <> "\n2. Use pontuação correta (vírgulas, pontos, interrogações, exclamações) para refletir a fala."
  <> "\n3. Separe em parágrafos por mudança de assunto ou pausa longa."
  <> "\n4. NÃO inclua resumo, análise, comentários, descrições do áudio ou formatação markdown."
  <> "\n5. NÃO inclua timestamps."
  <> "\n6. NÃO cumprimente ou se apresente."
  <> "\n7. Inicie a resposta exatamente com \""
  <> inicio_audio
  <> "\" seguido de quebra de linha."
  <> "\n8. Finalize exatamente com \"Fim da transcrição\"."
}

pub fn montar_para_video(config: Config, legenda: Option(String)) -> String {
  montar_para_video_com_audio(config, legenda, True)
}

pub fn montar_para_video_com_audio(
  config: Config,
  legenda: Option(String),
  tem_audio: Bool,
) -> String {
  let regra_audio = case tem_audio {
    False ->
      "\n- ATENÇÃO AO ÁUDIO: Este vídeo é MUDO ou uma animação/GIF SEM ÁUDIO. NÃO invente, não deduza e não alucine falas, músicas, gritos, sons ou ruídos com base na ação visual. Não faça NENHUMA menção a som, silêncio, áudio ou fala na sua resposta. Descreva exclusivamente as ações e elementos visuais observáveis."
    True ->
      "\n- TRANSCRIÇÃO OBRIGATÓRIA DAS FALAS E ÁUDIO: Se houver qualquer fala, diálogo, narração ou explicação audível na gravação, é OBRIGATÓRIO transcrever na íntegra tudo o que for dito pelo(s) falante(s). NÃO resuma as falas, NÃO omita o que foi dito e NÃO reduza o discurso a descrições genéricas como 'falando com o interlocutor' — transcreva as palavras reais faladas. Na resposta, inclua uma seção clara \"Transcrição da fala:\" contendo o texto falado transcrito. A concisão do modo curto aplica-se apenas aos detalhes visuais, NUNCA à transcrição das falas. NUNCA deduza ou invente falas ou sons baseando-se apenas em gestos ou instrumentos visíveis."
  }
  prefixo_sistema(config)
  <> "Faça a audiodescrição e a transcrição deste vídeo em "
  <> config.idioma
  <> ". REGRAS:"
  <> regra_recusa_visual()
  <> "\n- Descreva ações, personagens, cenários e mudanças de cena em sequência cronológica."
  <> "\n- Inclua: cores, posições espaciais, expressões faciais, gestos, vestuário e ambiente."
  <> regra_audio
  <> "\n- Transcreva na íntegra qualquer texto visível na tela (títulos, legendas, créditos, placas)."
  <> "\n- Identifique pessoas por nome (se reconhecíveis) ou por atributo físico visível."
  <> "\n- Seja objetiva: descreva apenas o observável, sem interpretar intenções ou estados mentais."
  <> "\n- Use tempo presente, voz ativa e terceira pessoa."
  <> "\n- Linguagem clara e precisa. Não inclua timestamps."
  <> sufixo_modo(config)
  <> sufixo_legenda(legenda)
  <> sem_introducao()
  <> delimitadores_resposta(inicio_video, "Fim da audiodescrição")
}

pub fn montar_para_legenda(config: Config) -> String {
  prefixo_sistema(config)
  <> "Transcreva a trilha de áudio deste vídeo em "
  <> config.idioma
  <> ", gerando legendas acessíveis para pessoas surdas ou com deficiência auditiva."
  <> regra_recusa_visual()
  <> "\n- Identifique os falantes quando houver mais de um."
  <> "\n- Descreva sons relevantes entre colchetes (ex: [aplausos], [música de fundo])."
  <> "\n- Transcreva textos visíveis na tela que complementem o áudio."
  <> "\n- Se o vídeo for mudo ou não tiver áudio, informe que não há trilha sonora audível."
  <> sem_introducao()
  <> delimitadores_resposta(inicio_transcricao_video, "Fim da transcrição")
}

pub fn montar_para_documento(
  config: Config,
  legenda: Option(String),
) -> String {
  prefixo_sistema(config)
  <> "Analise e descreva detalhadamente este documento em "
  <> config.idioma
  <> ". REGRAS DE ACESSIBILIDADE E ESTRUTURA:"
  <> regra_recusa_documento()
  <> "\n- Identifique claramente a natureza do documento (boleto bancário, conta de água/luz/energia/telefone, fatura de cartão, comprovante, contrato, relatório, etc.)."
  <> "\n- Se for conta, boleto ou cobrança, destaque com clareza:"
  <> "\n  1. Emissor ou Beneficiário (quem recebe);"
  <> "\n  2. Valor total a pagar;"
  <> "\n  3. Data de vencimento;"
  <> "\n  4. Linha digitável do código de barras (transcreva todos os números sem omitir dígitos) ou código/chave PIX copia-e-cola se presente;"
  <> "\n  5. Pagador ou titular identificado."
  <> "\n- Se for contrato ou documento jurídico/administrativo, resuma:"
  <> "\n  1. As partes envolvidas;"
  <> "\n  2. O objetivo principal do contrato;"
  <> "\n  3. Prazos, vigência, valores e cláusulas essenciais."
  <> "\n- Apresente as informações de forma limpa, direta e sequencial, acessível para leitura por sintetizador de voz (sem tabelas ASCII com pipes '|')."
  <> sufixo_modo(config)
  <> sufixo_legenda(legenda)
  <> sem_introducao()
  <> delimitadores_resposta(inicio_documento, "Fim da descrição")
}

pub fn montar_para_sticker(
  config: Config,
  contexto_sticker: Option(String),
) -> String {
  prefixo_sistema(config)
  <> "Faça a audiodescrição deste sticker em "
  <> config.idioma
  <> ". REGRAS:"
  <> regra_recusa_visual()
  <> "\n- Identifique o que está acontecendo no sticker (meme, personagem, texto)."
  <> "\n- Descreva primeiro o conteúdo visual; depois, quando fizer sentido, explique o humor, ironia ou referência cultural."
  <> "\n- Se houver texto no sticker, transcreva-o e comente sobre ele."
  <> sufixo_modo(config)
  <> sufixo_contexto_sticker(contexto_sticker)
  <> sem_introducao()
  <> delimitadores_resposta(inicio_sticker, "Fim da audiodescrição")
}

pub fn montar_para_sticker_animado(
  config: Config,
  contexto_sticker: Option(String),
) -> String {
  prefixo_sistema(config)
  <> "Faça a audiodescrição deste sticker animado em "
  <> config.idioma
  <> ". REGRAS:"
  <> regra_recusa_visual()
  <> "\n- Analise a animação inteira em ordem cronológica, não apenas o primeiro quadro."
  <> "\n- Transcreva todo texto que apareça em qualquer momento da animação."
  <> "\n- Descreva movimento, entrada e saída de elementos, expressões, personagens e cenário."
  <> "\n- Explique o humor, ironia ou referência cultural quando fizer sentido."
  <> sufixo_modo(config)
  <> sufixo_contexto_sticker(contexto_sticker)
  <> sem_introducao()
  <> delimitadores_resposta(inicio_sticker, "Fim da audiodescrição")
}

pub fn montar_followup_video(
  config: Config,
  historico: List(Turno),
  pergunta: String,
) -> String {
  let cabecalho =
    "Você é Amélie, uma assistente de IA no WhatsApp focada em acessibilidade e análise de mídias. "
    <> "Responda em "
    <> config.idioma
    <> ".\n\n"
    <> "CONTEXTO: O usuário enviou o vídeo anexado anteriormente e agora fez uma pergunta de acompanhamento sobre ele.\n\n"
    <> "DIRETRIZ DE SEGURANÇA:"
    <> regra_recusa_visual()
    <> "\n\n"
    <> "DIRETRIZ ESTRITA DE ESCOPO:\n"
    <> "- Responda APENAS se a mensagem do usuário for uma pergunta, dúvida ou comentário diretamente relacionado aos elementos visuais, falas, áudios, pessoas ou acontecimentos deste vídeo.\n"
    <> "- Se a mensagem do usuário for sobre qualquer outro assunto (como redação, melhoria de texto, programação, conhecimentos gerais, bate-papo casual ou tarefas desvinculadas do vídeo), RECUSE educadamente com a frase exata:\n"
    <> "\"Só posso tirar dúvidas diretamente relacionadas ao vídeo enviado. Para outros assuntos ou tarefas de texto, utilize o ChatGPT ou DeepSeek.\"\n\n"
    <> "DIRETRIZ DE RESPOSTA:\n"
    <> "- Se a dúvida for sobre o vídeo, seja concisa, direta, objetiva e útil.\n"
    <> "- Não invente fatos que não estejam presentes no vídeo."

  // O follow-up vai com o arquivo do vídeo (`processar_video`), que não
  // recebe turnos estruturados: aqui o histórico só pode ir no texto.
  let hist_str = montar_historico(historico, config.historico_max)

  [
    cabecalho,
    hist_str,
    "Pergunta do usuário sobre o vídeo: "
      <> truncar(pergunta, max_chars_texto_usuario),
  ]
  |> list.filter(fn(s) { s != "" })
  |> string.join("\n\n")
}
