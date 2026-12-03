import dominio/config
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/mensagem.{type Turno}
import dominio/provedores_config
import dominio/transacao
import dominio/video_contexto.{type VideoContexto}
import gleam/erlang/process
import gleam/int
import gleam/option.{type Option, None, Some}
import portas/config_porta.{type ConfigPorta, ConfigPorta}
import portas/grupo_porta.{type GrupoPorta, GrupoPorta}
import portas/historico_porta.{type HistoricoPorta, HistoricoPorta}
import portas/ia_porta.{type IAPorta, IAPorta}
import portas/mensageiro_porta.{type MensageiroPorta, MensageiroPorta}
import portas/ponte_porta.{type PontePorta, type StatusPonte, PontePorta}
import portas/prompt_porta.{type PromptPorta, PromptPorta}
import portas/spammer_porta.{type SpammerPorta, SpammerPorta}
import portas/telegram_porta.{type AcaoChat, type TelegramPorta, TelegramPorta}
import portas/transacao_porta.{type TransacaoPorta, TransacaoPorta}
import portas/usuario_porta.{type UsuarioPorta, UsuarioPorta}
import portas/video_contexto_porta.{type VideoContextoPorta, VideoContextoPorta}
import shell/despachante_ia
import shell/fila_midia
import shell/metricas
import shell/tratador/base.{type Portas, Portas}

// ---------------------------------------------------------------------------
// Ponte whatsmeow e Bot API do Telegram fakes (sem rede)
// ---------------------------------------------------------------------------

/// Ponte desligada: toda operação falha, como um bridge fora do ar.
pub fn ponte_inacessivel() -> PontePorta {
  let falha = "ponte fake inacessível"
  PontePorta(
    checar_status: fn() { Error(erro.comunicacao(falha)) },
    pedir_codigo_pareamento: fn(_) { Error(erro.comunicacao(falha)) },
    resetar_sessao: fn(_) { Error(erro.comunicacao(falha)) },
    buscar_pagina: fn(_) { Error(erro.comunicacao(falha)) },
  )
}

pub fn ponte_com_status(status: StatusPonte) -> PontePorta {
  PontePorta(..ponte_inacessivel(), checar_status: fn() { Ok(status) })
}

/// Bot API que baixa `arquivo` e registra cada sinalização em `ref`.
pub fn telegram_api(
  arquivo: Result(BitArray, Erro),
  ref: process.Subject(AcaoChat),
) -> TelegramPorta {
  TelegramPorta(
    obter_updates: fn(_) {
      telegram_porta.FalhaPolling(aviso: None, esperar_ms: 0)
    },
    sinalizar: fn(_, acao) {
      process.send(ref, acao)
      Ok(Nil)
    },
    baixar_arquivo: fn(_) { arquivo },
  )
}

// ---------------------------------------------------------------------------
// Mensageiro fake
// ---------------------------------------------------------------------------

pub fn mensageiro_ok() -> MensageiroPorta {
  MensageiroPorta(
    enviar: fn(_, _) { Ok(Nil) },
    enviar_citando: fn(_, _, _, _) { Ok(Nil) },
    reagir: fn(_, _, _, _) { Ok(Nil) },
  )
}

pub fn mensageiro_capturar(
  ref: process.Subject(#(IdChat, String)),
) -> MensageiroPorta {
  MensageiroPorta(
    enviar: fn(chat_id, texto) {
      process.send(ref, #(chat_id, texto))
      Ok(Nil)
    },
    enviar_citando: fn(chat_id, _quoted_id, _quoted_sender, texto) {
      process.send(ref, #(chat_id, texto))
      Ok(Nil)
    },
    reagir: fn(_, _, _, _) { Ok(Nil) },
  )
}

pub fn mensageiro_erro(e: Erro) -> MensageiroPorta {
  MensageiroPorta(
    enviar: fn(_, _) { Error(e) },
    enviar_citando: fn(_, _, _, _) { Error(e) },
    reagir: fn(_, _, _, _) { Error(e) },
  )
}

// ---------------------------------------------------------------------------
// IA fake
// ---------------------------------------------------------------------------

pub fn ia_ok(resposta: String) -> IAPorta {
  IAPorta(
    gerar_texto: fn(_, _, _) { Ok(resposta) },
    processar_imagem: fn(_, _, _, _) { Ok(resposta) },
    processar_audio: fn(_, _, _, _) { Ok(resposta) },
    processar_video: fn(_, _, _) { Ok(resposta) },
    processar_documento: fn(_, _, _, _) { Ok(resposta) },
    fazer_upload_video: fn(_, _) { Ok("https://files.google.com/fake-uri") },
    aguardar_video_ativo: fn(_) { Ok(Nil) },
    deletar_arquivo: fn(_) { Ok(Nil) },
  )
}

pub fn ia_erro(e: Erro) -> IAPorta {
  IAPorta(
    gerar_texto: fn(_, _, _) { Error(e) },
    processar_imagem: fn(_, _, _, _) { Error(e) },
    processar_audio: fn(_, _, _, _) { Error(e) },
    processar_video: fn(_, _, _) { Error(e) },
    processar_documento: fn(_, _, _, _) { Error(e) },
    fazer_upload_video: fn(_, _) { Error(e) },
    aguardar_video_ativo: fn(_) { Error(e) },
    deletar_arquivo: fn(_) { Error(e) },
  )
}

pub fn ia_capturar_prompt(ref: process.Subject(String)) -> IAPorta {
  IAPorta(
    gerar_texto: fn(prompt, _, _) {
      process.send(ref, prompt)
      Ok("resposta fake")
    },
    processar_imagem: fn(_, _, prompt, _) {
      process.send(ref, prompt)
      Ok("descrição fake")
    },
    processar_audio: fn(_, _, _, _) { Ok("transcrição fake") },
    processar_video: fn(_, prompt, _) {
      process.send(ref, prompt)
      Ok("análise fake")
    },
    processar_documento: fn(_, _, prompt, _) {
      process.send(ref, prompt)
      Ok("extração fake")
    },
    fazer_upload_video: fn(_, _) { Ok("https://files.google.com/fake-uri") },
    aguardar_video_ativo: fn(_) { Ok(Nil) },
    deletar_arquivo: fn(_) { Ok(Nil) },
  )
}

pub fn despachante_ia_ok(resposta: String) -> despachante_ia.DespachanteIA {
  despachante_ia.DespachanteIA(
    gemini: ia_ok(resposta),
    openrouter: ia_ok(resposta),
  )
}

pub fn despachante_ia_erro(e: Erro) -> despachante_ia.DespachanteIA {
  despachante_ia.DespachanteIA(gemini: ia_erro(e), openrouter: ia_erro(e))
}

// ---------------------------------------------------------------------------
// Config fake
// ---------------------------------------------------------------------------

pub fn config_ok(cfg) -> ConfigPorta {
  ConfigPorta(
    obter: fn(_) { Ok(cfg) },
    salvar: fn(_) { Ok(Nil) },
    resetar: fn(_) { Ok(Nil) },
  )
}

pub fn config_erro(e: Erro) -> ConfigPorta {
  ConfigPorta(
    obter: fn(_) { Error(e) },
    salvar: fn(_) { Error(e) },
    resetar: fn(_) { Error(e) },
  )
}

// Captura cada Config passado a `salvar` no Subject.
pub fn config_capturar(ref: process.Subject(config.Config)) -> ConfigPorta {
  ConfigPorta(
    obter: fn(chat_id) { Ok(config.padrao(chat_id)) },
    salvar: fn(cfg) {
      process.send(ref, cfg)
      Ok(Nil)
    },
    resetar: fn(_) { Ok(Nil) },
  )
}

// ---------------------------------------------------------------------------
// Histórico fake
// ---------------------------------------------------------------------------

pub fn historico_vazio() -> HistoricoPorta {
  historico_com([])
}

pub fn historico_com_midia() -> HistoricoPorta {
  historico_com([
    mensagem.TurnoUsuario("[imagem]"),
    mensagem.TurnoAssistente(
      "Audiodescrição da imagem: Uma xícara de café sobre a mesa.",
    ),
  ])
}

pub fn historico_com(turnos: List(Turno)) -> HistoricoPorta {
  HistoricoPorta(
    obter: fn(_) { Ok(turnos) },
    adicionar: fn(_, _) { Ok(Nil) },
    limpar: fn(_) { Ok(Nil) },
  )
}

pub fn historico_erro(e: Erro) -> HistoricoPorta {
  HistoricoPorta(
    obter: fn(_) { Error(e) },
    adicionar: fn(_, _) { Error(e) },
    limpar: fn(_) { Error(e) },
  )
}

// Captura cada chat_id passado a `limpar` no Subject.
pub fn historico_capturar_limpezas(
  ref: process.Subject(IdChat),
) -> HistoricoPorta {
  HistoricoPorta(
    obter: fn(_) { Ok([]) },
    adicionar: fn(_, _) { Ok(Nil) },
    limpar: fn(chat_id) {
      process.send(ref, chat_id)
      Ok(Nil)
    },
  )
}

pub fn provedores_config_ok() -> provedores_config.ProvedoresConfig {
  provedores_config.padrao()
}

pub fn usuario_noop() -> UsuarioPorta {
  UsuarioPorta(
    registrar: fn(_cid) { Ok(Nil) },
    contar: fn() { Ok(0) },
    listar: fn() { Ok([]) },
  )
}

pub fn prompt_noop() -> PromptPorta {
  PromptPorta(
    definir: fn(_cid, _nome, _texto) { Ok(Nil) },
    obter: fn(_cid, _nome) { Ok(None) },
    listar: fn(_cid) { Ok([]) },
    excluir: fn(_cid, _nome) { Ok(Nil) },
  )
}

pub fn grupo_noop() -> GrupoPorta {
  GrupoPorta(registrar: fn(_cid, _nome) { Ok(Nil) }, listar: fn() { Ok([]) })
}

pub fn transacao_noop() -> TransacaoPorta {
  TransacaoPorta(
    registrar: fn(tx) {
      Ok(transacao.Transacao(
        id: Some(1),
        chat_id: tx.chat_id,
        remetente: tx.remetente,
        tipo: tx.tipo,
        conteudo: tx.conteudo,
        status: tx.status,
        criado_em: tx.criado_em,
        atualizado_em: tx.atualizado_em,
        tentativas: tx.tentativas,
        erro: tx.erro,
      ))
    },
    atualizar_status: fn(_, _) { Ok(Nil) },
    atualizar_erro: fn(_, _, _) { Ok(Nil) },
    obter_pendentes: fn() { Ok([]) },
    obter_por_chat: fn(_) { Ok([]) },
    marcar_entregue: fn(_) { Ok(Nil) },
    limpar_antigas: fn() { Ok(Nil) },
    foi_recebida: fn(_, _) { Ok(False) },
    marcar_recebida: fn(_, _) { Ok(Nil) },
  )
}

pub type EventoTransacao {
  Registrada(transacao.Transacao)
  ErroAtualizado(id: Int, mensagem: String, tentativas: Int)
  MarcadaEntregue(id: Int)
}

pub fn transacao_capturar(
  ref: process.Subject(EventoTransacao),
) -> TransacaoPorta {
  TransacaoPorta(
    registrar: fn(tx) {
      let registrada =
        transacao.Transacao(
          id: Some(1),
          chat_id: tx.chat_id,
          remetente: tx.remetente,
          tipo: tx.tipo,
          conteudo: tx.conteudo,
          status: tx.status,
          criado_em: tx.criado_em,
          atualizado_em: tx.atualizado_em,
          tentativas: tx.tentativas,
          erro: tx.erro,
        )
      process.send(ref, Registrada(registrada))
      Ok(registrada)
    },
    atualizar_status: fn(_, _) { Ok(Nil) },
    atualizar_erro: fn(id, mensagem, tentativas) {
      process.send(ref, ErroAtualizado(id, mensagem, tentativas))
      Ok(Nil)
    },
    obter_pendentes: fn() { Ok([]) },
    obter_por_chat: fn(_) { Ok([]) },
    marcar_entregue: fn(id) {
      process.send(ref, MarcadaEntregue(id))
      Ok(Nil)
    },
    limpar_antigas: fn() { Ok(Nil) },
    foi_recebida: fn(_, _) { Ok(False) },
    marcar_recebida: fn(_, _) { Ok(Nil) },
  )
}

pub fn spammer_noop() -> SpammerPorta {
  SpammerPorta(
    registrar: fn(_, _, _, _, _) { Ok(Nil) },
    listar_recentes: fn(_) { Ok([]) },
    listar_top: fn(_) { Ok([]) },
    contar: fn() { Ok(0) },
  )
}

pub type EventoSpammer {
  IncidenteRegistrado(
    chat_id: IdChat,
    remetente: IdChat,
    telefone: String,
    motivo: String,
    strike: Int,
  )
}

pub fn spammer_capturar(ref: process.Subject(EventoSpammer)) -> SpammerPorta {
  SpammerPorta(
    registrar: fn(chat_id, remetente, telefone, motivo, strike) {
      process.send(
        ref,
        IncidenteRegistrado(chat_id, remetente, telefone, motivo, strike),
      )
      Ok(Nil)
    },
    listar_recentes: fn(_) { Ok([]) },
    listar_top: fn(_) { Ok([]) },
    contar: fn() { Ok(0) },
  )
}

// ---------------------------------------------------------------------------
// Contexto de vídeo fake
// ---------------------------------------------------------------------------

pub fn video_contexto_noop() -> VideoContextoPorta {
  VideoContextoPorta(
    obter: fn(_) { Ok(None) },
    salvar: fn(_) { Ok(Nil) },
    decrementar_perguntas: fn(_) { Ok(0) },
    remover: fn(_) { Ok(None) },
    limpar_expirados: fn(_) { Ok([]) },
  )
}

pub fn video_contexto_com(ctx: Option(VideoContexto)) -> VideoContextoPorta {
  VideoContextoPorta(
    obter: fn(_) { Ok(ctx) },
    salvar: fn(_) { Ok(Nil) },
    decrementar_perguntas: fn(_) { Ok(1) },
    remover: fn(_) { Ok(option.map(ctx, fn(c) { c.uri })) },
    limpar_expirados: fn(_) { Ok([]) },
  )
}

pub type EventoVideoContexto {
  VideoObtido(chat_id: IdChat)
  VideoSalvo(VideoContexto)
  VideoPerguntasDecrementadas(chat_id: IdChat)
  VideoRemovido(chat_id: IdChat)
}

pub fn video_contexto_capturar(
  ctx: Option(VideoContexto),
  ref: process.Subject(EventoVideoContexto),
) -> VideoContextoPorta {
  VideoContextoPorta(
    obter: fn(chat_id) {
      process.send(ref, VideoObtido(chat_id))
      Ok(ctx)
    },
    salvar: fn(c) {
      process.send(ref, VideoSalvo(c))
      Ok(Nil)
    },
    decrementar_perguntas: fn(chat_id) {
      process.send(ref, VideoPerguntasDecrementadas(chat_id))
      Ok(case ctx {
        Some(c) -> int.max(0, c.perguntas_restantes - 1)
        None -> 0
      })
    },
    remover: fn(chat_id) {
      process.send(ref, VideoRemovido(chat_id))
      Ok(option.map(ctx, fn(c) { c.uri }))
    },
    limpar_expirados: fn(_) { Ok([]) },
  )
}

// ---------------------------------------------------------------------------
import shell/anti_spam

// ---------------------------------------------------------------------------
// Portas completas para testes de integração
// ---------------------------------------------------------------------------

pub fn anti_spam_ok() -> anti_spam.AntiSpam {
  let assert Ok(a) = anti_spam.iniciar(option.None)
  a
}

pub fn portas_ok(cfg, resposta_ia: String) -> Portas {
  let fila = case fila_midia.iniciar_todas() {
    Ok(f) -> f
    Error(_) -> panic as "falha ao iniciar fila de mídia nos testes"
  }
  let met = case metricas.iniciar() {
    Ok(m) -> m
    Error(_) -> panic as "falha ao iniciar métricas nos testes"
  }
  let spam = anti_spam_ok()
  Portas(
    mensageiro: mensageiro_ok(),
    despachante_ia: despachante_ia_ok(resposta_ia),
    config: config_ok(cfg),
    historico: historico_vazio(),
    fila: fila,
    prompts: prompt_noop(),
    metricas: met,
    usuarios: usuario_noop(),
    grupos: grupo_noop(),
    transacoes: transacao_noop(),
    provedores_config: provedores_config.padrao(),
    anti_spam: spam,
    spammers: spammer_noop(),
    video_contexto: video_contexto_noop(),
    ponte: ponte_inacessivel(),
  )
}
