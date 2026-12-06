import core/processador
import dominio/acao.{
  BuscarUrlEResponder, ConsultarStatus, EnfileirarMidia, EnviarResposta,
  GerarEEnviar, MidiaAudio, MidiaImagem, MidiaSticker, MidiaVideo, NaoResponder,
  ResetarWhatsApp, SnapshotHistorico,
}
import dominio/mensagem
import gleam/string
import gleeunit/should
import helpers/fixtures

pub fn processar_texto_frio_sem_midia_orienta_usuario_test() {
  let msg = fixtures.mensagem_texto("Olá, tudo bem?")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([EnviarResposta(para: _, corpo: corpo)]) = result
  string.contains(corpo, "especializada na análise e acessibilidade de mídias")
  |> should.be_true
}

pub fn processar_texto_com_midia_no_historico_test() {
  let msg = fixtures.mensagem_texto("O que tem na foto?")
  let cfg = fixtures.config_padrao()
  let hist = fixtures.historico_com_midia()
  let result = processador.processar(msg, cfg, hist, processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([GerarEEnviar(para: _, prompt: prompt)]) = result
  string.contains(prompt, "O que tem na foto?") |> should.be_true
}

pub fn processar_texto_admin_sem_midia_no_historico_responde_com_ia_test() {
  let msg = fixtures.mensagem_texto("Pergunta direta do admin")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.Administrador)
  let assert Ok([GerarEEnviar(para: _, prompt: prompt)]) = result
  string.contains(prompt, "Pergunta direta do admin") |> should.be_true
}

pub fn processar_texto_usuario_comum_com_marcador_no_historico_nao_destrava_test() {
  let msg = fixtures.mensagem_texto("Pergunta comum")
  let cfg = fixtures.config_padrao()
  let hist = [mensagem.TurnoUsuario("[admin]")]
  let result = processador.processar(msg, cfg, hist, processador.UsuarioComum)
  let assert Ok([EnviarResposta(para: _, corpo: corpo)]) = result
  string.contains(corpo, "especializada na análise e acessibilidade de mídias")
  |> should.be_true
}

pub fn processar_texto_vazio_retorna_erro_test() {
  let msg = fixtures.mensagem_texto("   ")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_error
}

pub fn processar_texto_longo_test() {
  let texto_longo = string.repeat("a", 4097)
  let msg = fixtures.mensagem_texto(texto_longo)
  let cfg = fixtures.config_padrao()
  let hist = fixtures.historico_com_midia()
  let result = processador.processar(msg, cfg, hist, processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([GerarEEnviar(para: _, prompt: prompt)]) = result
  string.contains(prompt, string.repeat("a", 4000)) |> should.be_true
  string.contains(prompt, texto_longo) |> should.be_false
}

pub fn processar_comando_ponto_no_texto_test() {
  let msg = fixtures.mensagem_texto(".ajuda")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  // Comandos retornam EnviarResposta (direto, sem IA)
  let assert Ok([EnviarResposta(_, _)]) = result
}

pub fn processar_imagem_ativa_test() {
  let msg = fixtures.mensagem_imagem()
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([EnfileirarMidia(_, MidiaImagem)]) = result
}

pub fn processar_imagem_desativada_test() {
  let msg = fixtures.mensagem_imagem()
  let cfg = fixtures.config_midia_off()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([NaoResponder]) = result
}

pub fn processar_audio_ativo_test() {
  let msg = fixtures.mensagem_audio()
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([EnfileirarMidia(_, MidiaAudio)]) = result
}

pub fn processar_video_ativo_test() {
  let msg = fixtures.mensagem_video()
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([EnfileirarMidia(_, MidiaVideo)]) = result
}

pub fn processar_sticker_ativo_test() {
  let msg = fixtures.mensagem_sticker()
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([EnfileirarMidia(_, MidiaSticker)]) = result
}

pub fn processar_midia_indisponivel_responde_direto_test() {
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_texto(""),
      corpo: mensagem.MidiaIndisponivel("Mídia indisponível."),
    )
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([EnviarResposta(_, "Mídia indisponível.")]) = result
}

pub fn processar_mensagem_propria_retorna_nao_responder_test() {
  // remetente terminando em ":bot" é self-message
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_texto("echo"),
      remetente: fixtures.id("bot@c.us:bot"),
    )
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([acao.NaoResponder]) = result
}

pub fn processar_grupo_sem_mencao_ignora_test() {
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_texto("Oie pessoal"),
      em_grupo: True,
      menciona_bot: False,
    )
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([acao.NaoResponder]) = result
}

pub fn processar_grupo_com_mencao_ignora_test() {
  // A Amélie não atua em grupos, nem quando mencionada.
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_texto("@amelie como está?"),
      em_grupo: True,
      menciona_bot: True,
    )
  let cfg = fixtures.config_padrao()
  let result =
    processador.processar(
      msg,
      cfg,
      fixtures.historico_com_midia(),
      processador.UsuarioComum,
    )
  let assert Ok([acao.NaoResponder]) = result
}

pub fn processar_grupo_com_mencao_sem_midia_ignora_test() {
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_texto("@amelie como está?"),
      em_grupo: True,
      menciona_bot: True,
    )
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  let assert Ok([acao.NaoResponder]) = result
}

// ---------------------------------------------------------------------------
// URLs de vídeo
// ---------------------------------------------------------------------------

pub fn processar_url_tiktok_video_ativo_test() {
  let msg =
    fixtures.mensagem_texto("https://www.tiktok.com/@user/video/123456789")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  result
  |> should.equal(
    Ok([EnviarResposta(cfg.chat_id, processador.aviso_link_video_desativado)]),
  )
}

pub fn processar_url_youtube_shorts_video_ativo_test() {
  let msg = fixtures.mensagem_texto("https://youtube.com/shorts/abcdefgh")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  result
  |> should.equal(
    Ok([EnviarResposta(cfg.chat_id, processador.aviso_link_video_desativado)]),
  )
}

pub fn processar_url_em_linha_propria_test() {
  let msg = fixtures.mensagem_texto("Olha isso:\nhttps://youtu.be/abcdefgh")
  let cfg = fixtures.config_midia_off()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([BuscarUrlEResponder(_, _, url)]) = result
  url |> should.equal("https://youtu.be/abcdefgh")
}

pub fn processar_url_depois_de_tab_test() {
  let msg = fixtures.mensagem_texto("Olha isso:\thttps://example.com/artigo")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([BuscarUrlEResponder(_, _, url)]) = result
  url |> should.equal("https://example.com/artigo")
}

pub fn processar_url_youtube_live_extrai_url_test() {
  let msg =
    fixtures.mensagem_texto(
      "Olha isso: https://www.youtube.com/live/abcdefgh?si=123.",
    )
  let cfg = fixtures.config_midia_off()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([BuscarUrlEResponder(_, _, url)]) = result
  url |> should.equal("https://www.youtube.com/live/abcdefgh?si=123")
}

pub fn processar_url_youtube_mobile_video_ativo_test() {
  let msg = fixtures.mensagem_texto("https://m.youtube.com/watch?v=abcdefgh")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  result
  |> should.equal(
    Ok([EnviarResposta(cfg.chat_id, processador.aviso_link_video_desativado)]),
  )
}

pub fn processar_url_instagram_reels_video_ativo_test() {
  let msg = fixtures.mensagem_texto("https://www.instagram.com/reels/ABC123/")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  result
  |> should.equal(
    Ok([EnviarResposta(cfg.chat_id, processador.aviso_link_video_desativado)]),
  )
}

pub fn processar_url_instagram_stories_video_ativo_test() {
  let msg =
    fixtures.mensagem_texto("https://www.instagram.com/stories/usuario/123456/")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  result
  |> should.equal(
    Ok([EnviarResposta(cfg.chat_id, processador.aviso_link_video_desativado)]),
  )
}

pub fn processar_url_video_inativo_cai_em_buscar_url_test() {
  let msg =
    fixtures.mensagem_texto("https://www.tiktok.com/@user/video/123456789")
  let cfg = fixtures.config_midia_off()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([BuscarUrlEResponder(_, _, _)]) = result
}

pub fn processar_url_comum_nao_e_video_test() {
  let msg = fixtures.mensagem_texto("https://example.com/artigo")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([BuscarUrlEResponder(_, _, _)]) = result
}

pub fn processar_grupo_comando_ignora_test() {
  // Em grupo, nem comando responde: .reset ou .modelo de um membro qualquer
  // mudariam a configuração do grupo inteiro.
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_texto(".ajuda"),
      em_grupo: True,
      menciona_bot: False,
    )
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  let assert Ok([acao.NaoResponder]) = result
}

pub fn processar_comando_status_test() {
  let msg = fixtures.mensagem_texto("/status")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([ConsultarStatus(chat_id)]) = result
  chat_id |> should.equal(cfg.chat_id)
}

pub fn processar_comando_reset_whatsapp_test() {
  let msg = fixtures.mensagem_texto("/reset_whatsapp 5531999990000")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([ResetarWhatsApp(chat_id, args)]) = result
  chat_id |> should.equal(cfg.chat_id)
  args |> should.equal("5531999990000")
}

pub fn processar_comando_resumo_ponto_test() {
  let msg = fixtures.mensagem_texto(".resumo")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([SnapshotHistorico(chat_id)]) = result
  chat_id |> should.equal(cfg.chat_id)
}

pub fn processar_comando_resumo_barra_test() {
  let msg = fixtures.mensagem_texto("/resumo")
  let cfg = fixtures.config_padrao()
  let result = processador.processar(msg, cfg, [], processador.UsuarioComum)
  result |> should.be_ok
  let assert Ok([SnapshotHistorico(chat_id)]) = result
  chat_id |> should.equal(cfg.chat_id)
}

fn url_extraida(texto: String) -> String {
  let msg = fixtures.mensagem_texto(texto)
  let assert Ok([BuscarUrlEResponder(_, _, url)]) =
    processador.processar(
      msg,
      fixtures.config_padrao(),
      [],
      processador.UsuarioComum,
    )
  url
}

pub fn processar_url_entre_sinais_test() {
  url_extraida("veja <https://example.com/a>")
  |> should.equal("https://example.com/a")
  url_extraida("(https://example.com/a).")
  |> should.equal("https://example.com/a")
  url_extraida("leia \"https://example.com/a\", depois")
  |> should.equal("https://example.com/a")
}

pub fn processar_url_preserva_parenteses_com_par_test() {
  url_extraida("ver https://pt.wikipedia.org/wiki/Mercúrio_(planeta).")
  |> should.equal("https://pt.wikipedia.org/wiki/Mercúrio_(planeta)")
  url_extraida("(ver https://pt.wikipedia.org/wiki/Mercúrio_(planeta))")
  |> should.equal("https://pt.wikipedia.org/wiki/Mercúrio_(planeta)")
}

pub fn boas_vindas_nao_sugere_link_de_video_desativado_test() {
  let msg = fixtures.mensagem_texto("Oi")
  let assert Ok([EnviarResposta(_, corpo)]) =
    processador.processar(
      msg,
      fixtures.config_padrao(),
      [],
      processador.UsuarioComum,
    )
  string.contains(corpo, "link de vídeo") |> should.be_false
}

pub fn tem_midia_no_historico_reconhece_documento_e_sticker_da_ia_test() {
  processador.tem_midia_no_historico([
    mensagem.TurnoAssistente("Descrição do documento: boleto pago."),
  ])
  |> should.be_true

  processador.tem_midia_no_historico([
    mensagem.TurnoAssistente("Audiodescrição do sticker: gato surpreso."),
  ])
  |> should.be_true
}
