import core/prompt/montador
import core/recusa_conteudo
import dominio/config.{Longo}
import dominio/mensagem
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import helpers/fixtures

pub fn montar_inclui_texto_usuario_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar("Qual é a capital do Brasil?", cfg)
  string.contains(prompt, "Qual é a capital do Brasil?") |> should.be_true
}

pub fn montar_inclui_prompt_padrao_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar("teste", cfg)
  string.contains(prompt, "Amélie") |> should.be_true
}

pub fn montar_inclui_idioma_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar("teste", cfg)
  string.contains(prompt, "pt-BR") |> should.be_true
}

pub fn montar_usa_prompt_personalizado_test() {
  let cfg = fixtures.config_com_prompt()
  let prompt = montador.montar("teste", cfg)
  string.contains(prompt, "assistente de testes") |> should.be_true
}

pub fn montar_nao_repete_o_historico_no_texto_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar("nova pergunta", cfg)
  string.contains(prompt, "Amélie: ") |> should.be_false
  string.contains(prompt, "Usuário: nova pergunta") |> should.be_true
}

pub fn montar_historico_vazio_sem_separador_extra_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar("só isso", cfg)
  string.starts_with(prompt, "\n\n") |> should.be_false
}

pub fn montar_para_imagem_sem_prompt_personalizado_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_imagem(cfg, None)
  string.contains(prompt, "imagem") |> should.be_true
}

pub fn montar_para_imagem_com_prompt_personalizado_test() {
  let cfg = fixtures.config_com_prompt()
  let prompt = montador.montar_para_imagem(cfg, None)
  string.contains(prompt, "assistente de testes") |> should.be_true
  string.contains(prompt, "imagem") |> should.be_true
}

pub fn montar_para_audio_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_audio(cfg)
  string.contains(prompt, "áudio") |> should.be_true
}

pub fn montar_para_video_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_video(cfg, None)
  string.contains(prompt, "vídeo") |> should.be_true
  string.contains(prompt, "TRANSCRIÇÃO OBRIGATÓRIA DAS FALAS E ÁUDIO")
  |> should.be_true
  string.contains(prompt, "NÃO resuma as falas") |> should.be_true
  string.contains(prompt, "NUNCA deduza ou invente falas") |> should.be_true
}

pub fn montar_para_video_sem_audio_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_video_com_audio(cfg, None, False)
  string.contains(prompt, "vídeo") |> should.be_true
  string.contains(prompt, "MUDO ou uma animação/GIF SEM ÁUDIO")
  |> should.be_true
  string.contains(prompt, "NÃO invente, não deduza e não alucine falas")
  |> should.be_true
  string.contains(prompt, "Não faça NENHUMA menção a som")
  |> should.be_true
}

pub fn montar_para_documento_sem_prompt_personalizado_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_documento(cfg, None)
  string.contains(prompt, "documento") |> should.be_true
}

pub fn montar_para_documento_com_prompt_personalizado_test() {
  let cfg = fixtures.config_com_prompt()
  let prompt = montador.montar_para_documento(cfg, None)
  string.contains(prompt, "assistente de testes") |> should.be_true
  string.contains(prompt, "documento") |> should.be_true
}

pub fn montar_para_sticker_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_sticker(cfg, None)
  string.contains(prompt, "sticker") |> should.be_true
  string.contains(prompt, "Audiodescrição do sticker") |> should.be_true
}

pub fn montar_para_sticker_com_contexto_test() {
  let cfg = fixtures.config_padrao()
  let prompt =
    montador.montar_para_sticker(
      cfg,
      Some("figurinha animada com personagem sorrindo"),
    )
  string.contains(prompt, "Contexto do sticker") |> should.be_true
  string.contains(prompt, "personagem sorrindo") |> should.be_true
}

pub fn montar_para_sticker_animado_test() {
  let cfg = fixtures.config_padrao()
  let prompt =
    montador.montar_para_sticker_animado(cfg, Some("figurinha/sticker animada"))
  string.contains(prompt, "sticker animado") |> should.be_true
  string.contains(prompt, "animação inteira") |> should.be_true
  string.contains(prompt, "Audiodescrição do sticker") |> should.be_true
}

// Testes para modo de descrição
pub fn montar_para_imagem_modo_longo_test() {
  let cfg = config.Config(..fixtures.config_padrao(), modo_descricao: Longo)
  let prompt = montador.montar_para_imagem(cfg, None)
  string.contains(prompt, "completa e detalhada") |> should.be_true
}

pub fn montar_para_imagem_modo_curto_test() {
  let cfg = fixtures.config_padrao()
  // curto is default
  let prompt = montador.montar_para_imagem(cfg, None)
  string.contains(prompt, "concisa e objetiva") |> should.be_true
}

// Testes para legenda
pub fn montar_para_legenda_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_legenda(cfg)
  string.contains(prompt, "legendas") |> should.be_true
  string.contains(prompt, "surdas") |> should.be_true
}

// Testes para caption (legenda da mídia)
pub fn montar_para_imagem_com_caption_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_imagem(cfg, Some("descreva as roupas"))
  string.contains(prompt, "descreva as roupas") |> should.be_true
  string.contains(prompt, "foco em") |> should.be_true
}

fn turnos(n: Int) -> List(mensagem.Turno) {
  int.range(from: n, to: 0, with: [], run: fn(acc, i) { [i, ..acc] })
  |> list.flat_map(fn(i) {
    let s = int.to_string(i)
    [
      mensagem.TurnoUsuario("pergunta " <> s),
      mensagem.TurnoAssistente("resposta " <> s),
    ]
  })
}

pub fn historico_para_ia_guarda_os_ultimos_max_turnos_test() {
  montador.historico_para_ia(turnos(20), 4)
  |> should.equal([
    mensagem.TurnoUsuario("pergunta 19"),
    mensagem.TurnoAssistente("resposta 19"),
    mensagem.TurnoUsuario("pergunta 20"),
    mensagem.TurnoAssistente("resposta 20"),
  ])
}

pub fn historico_para_ia_comeca_por_turno_do_usuario_test() {
  // Max ímpar corta no meio de um par: a resposta solta do início sai.
  montador.historico_para_ia(turnos(20), 3)
  |> should.equal([
    mensagem.TurnoUsuario("pergunta 20"),
    mensagem.TurnoAssistente("resposta 20"),
  ])
}

pub fn historico_para_ia_curto_fica_inteiro_test() {
  montador.historico_para_ia(turnos(2), 50) |> should.equal(turnos(2))
}

pub fn historico_para_ia_max_zero_ou_negativo_e_vazio_test() {
  montador.historico_para_ia(turnos(3), 0) |> should.equal([])
  montador.historico_para_ia(turnos(3), -1) |> should.equal([])
}

pub fn followup_video_respeita_max_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_followup_video(cfg, turnos(20), "e o final?")
  string.contains(prompt, "pergunta 1\n") |> should.be_false
  string.contains(prompt, "pergunta 20") |> should.be_true
}

pub fn montar_inclui_diretrizes_de_voz_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar("olá", cfg)
  string.contains(prompt, "sintetizadores de voz") |> should.be_true
  string.contains(prompt, "barras verticais") |> should.be_true
}

pub fn montar_para_documento_inclui_regras_acessibilidade_e_financeiras_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar_para_documento(cfg, None)
  string.contains(prompt, "boleto bancário") |> should.be_true
  string.contains(prompt, "vencimento") |> should.be_true
  string.contains(prompt, "código de barras") |> should.be_true
  string.contains(prompt, "PIX") |> should.be_true
  string.contains(prompt, "sintetizador de voz") |> should.be_true
  string.contains(prompt, "Descrição do documento") |> should.be_true
  string.contains(prompt, "Fim da descrição") |> should.be_true
}

pub fn formatar_conversa_formata_turnos_em_linhas_test() {
  let texto =
    montador.formatar_conversa([
      mensagem.TurnoUsuario("oi"),
      mensagem.TurnoAssistente("olá"),
    ])
  texto |> should.equal("Usuário: oi\nAmélie: olá")
}

pub fn delimitadores_e_prefixo_sistema_consistentes_test() {
  let cfg = fixtures.config_com_prompt()
  [
    montador.montar_para_legenda(cfg),
    montador.montar_para_sticker(cfg, None),
    montador.montar_para_sticker_animado(cfg, None),
    montador.montar_para_video(cfg, None),
  ]
  |> list.each(fn(p) {
    string.starts_with(p, "Você é um assistente de testes.\n\n")
    |> should.be_true
    string.contains(p, "Inicie sua resposta exatamente com \"")
    |> should.be_true
  })
}

// ---------------------------------------------------------------------------
// Regra de recusa: nudez, nudez parcial ou conteúdo sexual nas mídias
// visuais. A resposta é só a frase de recusa.
// ---------------------------------------------------------------------------

fn prompts_visuais() -> List(String) {
  let cfg = fixtures.config_padrao()
  [
    montador.montar_para_imagem(cfg, None),
    montador.montar_para_imagem(cfg, Some("descreva tudo")),
    montador.montar_para_video(cfg, None),
    montador.montar_para_video_com_audio(cfg, None, False),
    montador.montar_para_legenda(cfg),
    montador.montar_para_sticker(cfg, None),
    montador.montar_para_sticker_animado(cfg, None),
    montador.montar_para_documento(cfg, None),
    montador.montar_followup_video(cfg, [], "o que aparece?"),
  ]
}

pub fn midias_visuais_trazem_a_regra_de_recusa_test() {
  list.each(prompts_visuais(), fn(p) {
    string.contains(p, "\"" <> recusa_conteudo.frase_recusa <> "\"")
    |> should.be_true
    string.contains(p, "nudez explícita") |> should.be_true
    string.contains(p, "pornografia") |> should.be_true
    string.contains(p, "poses explicitamente eróticas") |> should.be_true
    string.contains(p, "Roupas cotidianas") |> should.be_true
  })
}

pub fn prompt_padrao_permite_estudos_saude_e_define_recusa_seca_test() {
  let cfg = fixtures.config_padrao()
  let prompt = montador.montar("ajude com o dever de casa", cfg)
  string.contains(prompt, "estudos, dever de casa") |> should.be_true
  string.contains(prompt, "saúde em texto") |> should.be_true
  string.contains(prompt, recusa_conteudo.frase_recusa) |> should.be_true
  string.contains(prompt, "redirecionamento curto e neutro") |> should.be_true
}

pub fn nenhum_prompt_manda_nao_censurar_test() {
  let cfg = fixtures.config_padrao()
  [montador.montar_para_audio(cfg), ..prompts_visuais()]
  |> list.each(fn(p) {
    string.contains(string.lowercase(p), "não censure") |> should.be_false
  })
}

pub fn descricao_segue_objetiva_test() {
  montador.montar_para_imagem(fixtures.config_padrao(), None)
  |> string.contains("descreva apenas o que é visível")
  |> should.be_true
}

pub fn transcricao_de_audio_nao_tem_regra_visual_test() {
  // Áudio não tem imagem: a fala é transcrita, e o filtro do provedor
  // continua valendo.
  montador.montar_para_audio(fixtures.config_padrao())
  |> string.contains(recusa_conteudo.frase_recusa)
  |> should.be_false
}

// ---------------------------------------------------------------------------
// Tetos de entrada e orçamento de caracteres do histórico (E1-02)
// ---------------------------------------------------------------------------

pub fn truncar_respeita_limite_e_preserva_curto_test() {
  montador.truncar("curto", 10) |> should.equal("curto")
  montador.truncar(string.repeat("a", 500), 100)
  |> string.length
  |> should.equal(100)
}

pub fn legenda_gigante_e_truncada_no_prompt_de_midia_test() {
  let cfg = fixtures.config_padrao()
  let gigante = string.repeat("x", 5000) <> "MARCADOR_FINAL"
  let prompt_img = montador.montar_para_imagem(cfg, Some(gigante))
  let prompt_vid = montador.montar_para_video(cfg, Some(gigante))

  string.contains(prompt_img, "MARCADOR_FINAL") |> should.be_false
  string.contains(prompt_vid, "MARCADOR_FINAL") |> should.be_false
}

pub fn texto_usuario_gigante_e_truncado_em_montar_e_followup_test() {
  let cfg = fixtures.config_padrao()
  let gigante = string.repeat("y", 6000) <> "MARCADOR_FIM"
  let prompt = montador.montar(gigante, cfg)
  let followup = montador.montar_followup_video(cfg, [], gigante)

  string.contains(prompt, "MARCADOR_FIM") |> should.be_false
  string.contains(followup, "MARCADOR_FIM") |> should.be_false
}

pub fn historico_para_ia_respeita_orcamento_de_caracteres_test() {
  let bloco = string.repeat("z", 5000)
  let hist = [
    mensagem.TurnoUsuario("antigo_1 " <> bloco),
    mensagem.TurnoAssistente("resp_1 " <> bloco),
    mensagem.TurnoUsuario("antigo_2 " <> bloco),
    mensagem.TurnoAssistente("resp_2 " <> bloco),
    mensagem.TurnoUsuario("recente_3 " <> bloco),
    mensagem.TurnoAssistente("resp_3 " <> bloco),
  ]

  let recortado = montador.historico_para_ia(hist, 50)
  let total_chars =
    list.fold(recortado, 0, fn(acc, t) {
      let c = case t {
        mensagem.TurnoUsuario(s) | mensagem.TurnoAssistente(s) -> s
      }
      acc + string.length(c)
    })

  // Cabe no orçamento de 16_000 chars e começa por TurnoUsuario
  { total_chars <= montador.max_chars_historico } |> should.be_true
  { list.length(recortado) < list.length(hist) } |> should.be_true
  case recortado {
    [mensagem.TurnoUsuario(primeiro), ..] ->
      string.contains(primeiro, "recente_3") |> should.be_true
    _ -> should.fail()
  }
}

// ---------------------------------------------------------------------------
// Blocos imutáveis de histórico e FTS5 na cauda (E3-02)
// ---------------------------------------------------------------------------

pub fn deve_selar_bloco_por_turnos_ou_caracteres_test() {
  montador.deve_selar_bloco(turnos(4)) |> should.be_false
  // 5 pares = 10 turnos
  montador.deve_selar_bloco(turnos(5)) |> should.be_true
  // 2 turnos mas > 12_000 chars
  montador.deve_selar_bloco([
    mensagem.TurnoUsuario(string.repeat("a", 6001)),
    mensagem.TurnoAssistente(string.repeat("b", 6000)),
  ])
  |> should.be_true
}

pub fn montar_resumo_bloco_inclui_conversa_test() {
  let prompt =
    montador.montar_resumo_bloco([
      mensagem.TurnoUsuario("Vamos revisar frações."),
      mensagem.TurnoAssistente("Combinado."),
    ])
  string.contains(prompt, "400 tokens") |> should.be_true
  string.contains(prompt, "Usuário: Vamos revisar frações.") |> should.be_true
}

pub fn historico_com_blocos_mantem_prefixo_estavel_e_fts_na_cauda_test() {
  let bloco = fn(i) {
    mensagem.BlocoResumo(
      id: i,
      indice_bloco: i,
      turno_inicio_id: i * 10 - 9,
      turno_fim_id: i * 10,
      resumo: "Resumo do bloco " <> int.to_string(i),
      criado_em: 1000 + i,
    )
  }
  let recentes = [
    bloco(1),
    bloco(2),
    bloco(3),
    bloco(4),
    bloco(5),
    bloco(6),
    bloco(7),
    bloco(8),
    bloco(9),
    bloco(10),
    bloco(11),
  ]
  let abertos = [mensagem.TurnoUsuario("pergunta aberta")]
  // Bloco 11 já está no prefixo (deve ser deduplicado); bloco 1 é antigo e vai na cauda.
  let fts = [bloco(11), bloco(1)]

  let resultado = montador.historico_com_blocos(recentes, abertos, fts, 50)

  montador.max_blocos_recentes_prefixo |> should.equal(10)
  // Prefixo começa pelo bloco 2 (últimos 10: 2..11).
  case resultado {
    [mensagem.TurnoUsuario(primeiro), ..] ->
      string.contains(primeiro, "[Memória · Bloco 2]") |> should.be_true
    _ -> should.fail()
  }
  // Cauda termina com o bloco 1 recuperado via FTS5 (sem duplicar bloco 11).
  let textos =
    list.map(resultado, fn(t) {
      case t {
        mensagem.TurnoUsuario(s) | mensagem.TurnoAssistente(s) -> s
      }
    })
  list.any(textos, fn(s) {
    string.contains(s, "[Memória recuperada · Bloco 1]")
  })
  |> should.be_true
  list.any(textos, fn(s) {
    string.contains(s, "[Memória recuperada · Bloco 11]")
  })
  |> should.be_false
}

pub fn historico_para_ia_corte_contiguo_sem_buracos_test() {
  // Um turno grande no meio deve interromper o recorte em vez de pular e
  // puxar turnos mais antigos menores (sem buracos nem fora de ordem).
  let hist = [
    mensagem.TurnoUsuario("antigo_curto"),
    mensagem.TurnoAssistente("resp_antiga_curta"),
    mensagem.TurnoUsuario("pergunta_meio"),
    mensagem.TurnoAssistente(string.repeat("x", 15_990)),
    mensagem.TurnoUsuario("recente_final"),
    mensagem.TurnoAssistente("resp_final"),
  ]
  let recortado = montador.historico_para_ia(hist, 50)
  let textos =
    list.map(recortado, fn(t) {
      case t {
        mensagem.TurnoUsuario(s) | mensagem.TurnoAssistente(s) -> s
      }
    })
  list.any(textos, fn(s) { s == "antigo_curto" }) |> should.be_false
  list.any(textos, fn(s) { s == "recente_final" }) |> should.be_true
}
