// Testes do processamento assíncrono da fila de mídia: descrição pela IA,
// entrega, histórico e contexto de vídeo para follow-up.

import core/recusa_conteudo
import dominio/acao.{
  MidiaAudio, MidiaDocumento, MidiaImagem, MidiaSticker, MidiaVideo,
}
import dominio/erro
import dominio/id_chat
import dominio/mensagem.{type Turno, Mensagem, TurnoAssistente, TurnoUsuario}
import dominio/video_contexto.{VideoContexto}
import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import helpers/fixtures
import helpers/portas_fake.{VideoRemovido, VideoSalvo}
import portas/historico_porta.{type HistoricoPorta, HistoricoPorta}
import portas/ia_porta.{type IAPorta, IAPorta}
import portas/mensageiro_porta.{type MensageiroPorta, MensageiroPorta}
import portas/video_contexto_porta.{type VideoContextoPorta}
import shell/fila_midia
import shell/metricas
import simplifile

const espera_ms = 2000

fn historico_capturar(ref: Subject(Turno)) -> HistoricoPorta {
  HistoricoPorta(
    obter: fn(_) { Ok([]) },
    adicionar: fn(_, turnos) {
      list.each(turnos, process.send(ref, _))
      Ok(Nil)
    },
    limpar: fn(_) { Ok(Nil) },
    obter_blocos: fn(_) { Ok([]) },
    salvar_bloco: fn(_, _, _, _) { Ok(Nil) },
    buscar_blocos: fn(_, _, _) { Ok([]) },
    obter_turnos_abertos: fn(_) { Ok([]) },
  )
}

fn contexto(
  ia: IAPorta,
  mensageiro: MensageiroPorta,
  historico: HistoricoPorta,
  video_contexto: VideoContextoPorta,
) -> fila_midia.Contexto {
  fila_midia.Contexto(
    cfg: fixtures.config_padrao(),
    ia:,
    mensageiro:,
    transacoes: portas_fake.transacao_noop(),
    historico:,
    video_contexto:,
    metricas: process.new_subject(),
    ao_recusar: fila_midia.recusa_padrao,
    atrasada: False,
  )
}

pub fn midia_atrasada_entrega_sem_reacoes_test() {
  let envios = process.new_subject()
  let reacoes = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_imagem()
  let mensageiro =
    MensageiroPorta(
      ..portas_fake.mensageiro_capturar(envios),
      reagir: fn(_, _, _, emoji) {
        process.send(reacoes, emoji)
        Ok(Nil)
      },
    )
  let ctx =
    fila_midia.Contexto(
      ..contexto(
        portas_fake.ia_ok("Descrição atrasada."),
        mensageiro,
        portas_fake.historico_vazio(),
        portas_fake.video_contexto_noop(),
      ),
      atrasada: True,
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, ctx)
  |> should.be_ok

  process.receive(envios, espera_ms)
  |> should.equal(Ok(#(msg.chat_id, "Descrição atrasada.")))
  process.receive(reacoes, 150) |> should.be_error
}

pub fn recusa_em_blackhole_nao_envia_resposta_nem_reacao_test() {
  let envios = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_imagem()
  let ctx =
    fila_midia.Contexto(
      ..contexto(
        portas_fake.ia_erro(erro.conteudo_recusado("finishReason=SAFETY")),
        portas_fake.mensageiro_capturar(envios),
        portas_fake.historico_vazio(),
        portas_fake.video_contexto_noop(),
      ),
      ao_recusar: fn(_) { None },
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, ctx)
  |> should.be_ok

  process.receive(envios, 200) |> should.be_error
}

pub fn imagem_com_legenda_entrega_e_grava_historico_test() {
  let envios = process.new_subject()
  let turnos = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = Mensagem(..fixtures.mensagem_imagem(), legenda: Some("meu gato"))
  let ctx =
    contexto(
      portas_fake.ia_ok("Um gato laranja no sofá."),
      portas_fake.mensageiro_capturar(envios),
      historico_capturar(turnos),
      portas_fake.video_contexto_noop(),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, ctx)
  |> should.be_ok

  let assert Ok(#(para, texto)) = process.receive(envios, espera_ms)
  para |> should.equal(msg.chat_id)
  texto |> should.equal("Um gato laranja no sofá.")
  process.receive(turnos, espera_ms)
  |> should.equal(Ok(TurnoUsuario("[imagem] meu gato")))
  process.receive(turnos, espera_ms)
  |> should.equal(Ok(TurnoAssistente("Um gato laranja no sofá.")))
}

pub fn audio_remove_timestamps_da_transcricao_test() {
  let envios = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_audio()
  let ctx =
    contexto(
      portas_fake.ia_ok("00:01 Olá, tudo bem?\n\n\n\n00:05 Até logo."),
      portas_fake.mensageiro_capturar(envios),
      portas_fake.historico_vazio(),
      portas_fake.video_contexto_noop(),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaAudio, ctx)
  |> should.be_ok

  let assert Ok(#(_, texto)) = process.receive(envios, espera_ms)
  string.contains(texto, "00:0") |> should.be_false
  string.contains(texto, "\n\n\n") |> should.be_false
  string.contains(texto, "Olá, tudo bem?") |> should.be_true
}

pub fn tipo_diferente_do_corpo_e_ignorado_test() {
  let envios = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_imagem()
  let ctx =
    contexto(
      portas_fake.ia_ok("não deveria ser entregue"),
      portas_fake.mensageiro_capturar(envios),
      portas_fake.historico_vazio(),
      portas_fake.video_contexto_noop(),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaAudio, ctx)
  |> should.be_ok

  process.receive(envios, 300) |> should.equal(Error(Nil))
}

pub fn video_apaga_arquivo_local_e_guarda_contexto_test() {
  let caminho = "/tmp/amelie_fila_midia_test_video.mp4"
  let assert Ok(_) = simplifile.write(caminho, "não é um vídeo de verdade")
  let envios = process.new_subject()
  let eventos = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg =
    Mensagem(
      ..fixtures.mensagem_video(),
      corpo: mensagem.Video(caminho_temp: caminho, mime: "video/mp4"),
    )
  let ctx =
    contexto(
      portas_fake.ia_ok("Uma pessoa caminhando na praia."),
      portas_fake.mensageiro_capturar(envios),
      portas_fake.historico_vazio(),
      portas_fake.video_contexto_capturar(None, eventos),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaVideo, ctx)
  |> should.be_ok

  let assert Ok(#(_, texto)) = process.receive(envios, espera_ms)
  texto |> should.equal("Uma pessoa caminhando na praia.")
  process.receive(eventos, espera_ms)
  |> should.equal(Ok(VideoRemovido(msg.chat_id)))
  let assert Ok(VideoSalvo(VideoContexto(
    chat_id: chat,
    uri: uri,
    perguntas_restantes: perguntas,
    ..,
  ))) = process.receive(eventos, espera_ms)
  chat |> should.equal(msg.chat_id)
  uri |> should.equal("https://files.google.com/fake-uri")
  perguntas |> should.equal(2)
  simplifile.is_file(caminho) |> should.equal(Ok(False))
}

pub fn video_com_falha_na_ia_apaga_upload_e_so_avisa_test() {
  let envios = process.new_subject()
  let apagados = process.new_subject()
  let eventos = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_video()
  let ia =
    IAPorta(
      ..portas_fake.ia_ok("não deveria ser entregue"),
      processar_video: fn(_, _, _) {
        Error(erro.ia_servico("modelo indisponível"))
      },
      deletar_arquivo: fn(uri) {
        process.send(apagados, uri)
        Ok(Nil)
      },
    )
  let ctx =
    contexto(
      ia,
      portas_fake.mensageiro_capturar(envios),
      portas_fake.historico_vazio(),
      portas_fake.video_contexto_capturar(None, eventos),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaVideo, ctx)
  |> should.be_ok

  process.receive(apagados, espera_ms)
  |> should.equal(Ok("https://files.google.com/fake-uri"))
  // Só o aviso de falha chega; a descrição nunca é entregue.
  process.receive(envios, espera_ms)
  |> should.equal(Ok(#(msg.chat_id, fila_midia.aviso_falha_midia)))
  process.receive(envios, 300) |> should.equal(Error(Nil))
  process.receive(eventos, 100) |> should.equal(Error(Nil))
}

pub fn aviso_de_falha_fica_auditado_para_reenvio_test() {
  // Com a sessão fora, o aviso fica na fila offline em vez de se perder.
  let eventos = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_imagem()
  let ctx =
    fila_midia.Contexto(
      ..contexto(
        portas_fake.ia_erro(erro.ia_invalida("bloqueado")),
        portas_fake.mensageiro_erro(erro.comunicacao("offline")),
        portas_fake.historico_vazio(),
        portas_fake.video_contexto_noop(),
      ),
      transacoes: portas_fake.transacao_capturar(eventos),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, ctx)
  |> should.be_ok

  let assert Ok(portas_fake.Registrada(tx)) =
    process.receive(eventos, espera_ms)
  tx.conteudo |> should.equal(fila_midia.aviso_falha_midia)
  let assert Ok(portas_fake.ErroAtualizado(1, _, 1)) =
    process.receive(eventos, espera_ms)
}

pub fn falha_da_ia_avisa_usuario_e_nao_grava_historico_test() {
  let envios = process.new_subject()
  let turnos = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_imagem()
  let ctx =
    contexto(
      portas_fake.ia_erro(erro.ia_invalida("bloqueado")),
      portas_fake.mensageiro_capturar(envios),
      historico_capturar(turnos),
      portas_fake.video_contexto_noop(),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, ctx)
  |> should.be_ok

  process.receive(envios, espera_ms)
  |> should.equal(Ok(#(msg.chat_id, fila_midia.aviso_falha_midia)))
  process.receive(turnos, 100) |> should.be_error
}

pub fn midia_concluida_conta_na_metrica_test() {
  // O /status mostrava "Mídias processadas: 0" com mídias atendidas.
  let assert Ok(contador) = metricas.iniciar()
  let envios = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_audio()
  let ctx =
    fila_midia.Contexto(
      ..contexto(
        portas_fake.ia_ok("Olá."),
        portas_fake.mensageiro_capturar(envios),
        portas_fake.historico_vazio(),
        portas_fake.video_contexto_noop(),
      ),
      metricas: contador,
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaAudio, ctx)
  |> should.be_ok

  let assert Ok(#(_, _)) = process.receive(envios, espera_ms)
  metricas.consultar(contador).audios |> should.equal(1)
}

pub fn midia_com_falha_nao_conta_na_metrica_test() {
  let assert Ok(contador) = metricas.iniciar()
  let envios = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_imagem()
  let ctx =
    fila_midia.Contexto(
      ..contexto(
        portas_fake.ia_erro(erro.ia_invalida("bloqueado")),
        portas_fake.mensageiro_capturar(envios),
        portas_fake.historico_vazio(),
        portas_fake.video_contexto_noop(),
      ),
      metricas: contador,
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, ctx)
  |> should.be_ok

  // O aviso de falha só sai depois que a IA falhou: a partir daí o
  // incremento, se houvesse, já teria sido contado.
  let assert Ok(#(_, aviso)) = process.receive(envios, espera_ms)
  aviso |> should.equal(fila_midia.aviso_falha_midia)
  metricas.consultar(contador).imagens |> should.equal(0)
}

pub fn job_que_quebra_avisa_e_nao_derruba_a_fila_test() {
  // Antes, o panic matava o ator do tipo e os jobs de trás se perdiam.
  let envios = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_imagem()
  let quebra =
    contexto(
      IAPorta(..portas_fake.ia_ok("x"), processar_imagem: fn(_, _, _, _) {
        panic as "falha simulada"
      }),
      portas_fake.mensageiro_capturar(envios),
      portas_fake.historico_vazio(),
      portas_fake.video_contexto_noop(),
    )
  let funciona =
    contexto(
      portas_fake.ia_ok("Um gato."),
      portas_fake.mensageiro_capturar(envios),
      portas_fake.historico_vazio(),
      portas_fake.video_contexto_noop(),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, quebra)
  |> should.be_ok
  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, funciona)
  |> should.be_ok

  let assert Ok(#(_, aviso)) = process.receive(envios, espera_ms)
  aviso |> should.equal(fila_midia.aviso_falha_midia)
  let assert Ok(#(_, descricao)) = process.receive(envios, espera_ms)
  descricao |> should.equal("Um gato.")
}

// ---------------------------------------------------------------------------
// Reações — no Telegram o receptor já reagiu antes do download
// ---------------------------------------------------------------------------

fn mensageiro_reacoes(ref: Subject(String)) -> MensageiroPorta {
  MensageiroPorta(
    enviar: fn(_, _) { Ok(Nil) },
    enviar_citando: fn(_, _, _, _) { Ok(Nil) },
    reagir: fn(_, _, _, emoji) {
      process.send(ref, emoji)
      Ok(Nil)
    },
  )
}

fn reacoes_de(msg: mensagem.Mensagem) -> List(String) {
  let reacoes = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let ctx =
    contexto(
      portas_fake.ia_ok("Um gato."),
      mensageiro_reacoes(reacoes),
      portas_fake.historico_vazio(),
      portas_fake.video_contexto_noop(),
    )
  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, ctx)
  |> should.be_ok
  coletar(reacoes, [])
}

fn coletar(ref: Subject(String), acc: List(String)) -> List(String) {
  case process.receive(ref, 500) {
    Ok(emoji) -> coletar(ref, [emoji, ..acc])
    Error(Nil) -> list.reverse(acc)
  }
}

pub fn whatsapp_reage_ao_iniciar_e_ao_concluir_test() {
  reacoes_de(fixtures.mensagem_imagem())
  |> should.equal(["⌛", "🆗"])
}

pub fn telegram_nao_repete_reacao_de_espera_test() {
  let tg = id_chat.telegram(860)
  Mensagem(
    ..fixtures.mensagem_imagem(),
    chat_id: tg,
    remetente: tg,
    message_id: Some("10"),
  )
  |> reacoes_de
  |> should.equal(["🆗"])
}

pub fn conteudo_recusado_recebe_so_a_mensagem_de_recusa_test() {
  // Recusa não é falha: o usuário recebe a mensagem fixa de recusa, não o
  // "tente enviar novamente", e nada vai para o histórico.
  let envios = process.new_subject()
  let turnos = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_imagem()
  let ctx =
    contexto(
      portas_fake.ia_erro(erro.conteudo_recusado("finishReason=SAFETY")),
      portas_fake.mensageiro_capturar(envios),
      historico_capturar(turnos),
      portas_fake.video_contexto_noop(),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaImagem, ctx)
  |> should.be_ok

  process.receive(envios, espera_ms)
  |> should.equal(Ok(#(msg.chat_id, recusa_conteudo.mensagem_usuario)))
  process.receive(envios, 300) |> should.equal(Error(Nil))
  process.receive(turnos, 100) |> should.be_error
}

pub fn video_recusado_e_apagado_e_nao_vira_contexto_test() {
  let envios = process.new_subject()
  let apagados = process.new_subject()
  let eventos = process.new_subject()
  let assert Ok(filas) = fila_midia.iniciar_todas()
  let msg = fixtures.mensagem_video()
  let ia =
    IAPorta(
      ..portas_fake.ia_ok("não deveria ser entregue"),
      processar_video: fn(_, _, _) {
        Error(erro.conteudo_recusado("blockReason=PROHIBITED_CONTENT"))
      },
      deletar_arquivo: fn(uri) {
        process.send(apagados, uri)
        Ok(Nil)
      },
    )
  let ctx =
    contexto(
      ia,
      portas_fake.mensageiro_capturar(envios),
      portas_fake.historico_vazio(),
      portas_fake.video_contexto_capturar(None, eventos),
    )

  fila_midia.enfileirar(filas, msg.chat_id, msg, MidiaVideo, ctx)
  |> should.be_ok

  process.receive(apagados, espera_ms)
  |> should.equal(Ok("https://files.google.com/fake-uri"))
  process.receive(envios, espera_ms)
  |> should.equal(Ok(#(msg.chat_id, recusa_conteudo.mensagem_usuario)))
  process.receive(envios, 300) |> should.equal(Error(Nil))
  process.receive(eventos, 100) |> should.equal(Error(Nil))
}

pub fn formatacao_logs_midia_test() {
  let assert Ok(chat_id) = id_chat.whatsapp("556399992832@s.whatsapp.net")
  let msg_com_id =
    Mensagem(
      ..fixtures.mensagem_imagem(),
      chat_id: chat_id,
      message_id: Some("3A28A99999"),
    )
  let msg_sem_id = Mensagem(..msg_com_id, message_id: None)

  fila_midia.rotulo_log(MidiaImagem) |> should.equal("Imagem")
  fila_midia.rotulo_log(MidiaAudio) |> should.equal("Áudio")
  fila_midia.rotulo_log(MidiaVideo) |> should.equal("Vídeo")
  fila_midia.rotulo_log(MidiaDocumento) |> should.equal("Doc")
  fila_midia.rotulo_log(MidiaSticker) |> should.equal("Sticker")

  fila_midia.formatar_inicio_log(MidiaImagem, msg_com_id, chat_id)
  |> should.equal(
    "[3A28A] [Imagem] Iniciando processamento para 5563****2832@s.whatsapp.net",
  )

  fila_midia.formatar_inicio_log(MidiaImagem, msg_sem_id, chat_id)
  |> should.equal(
    "[Imagem] Iniciando processamento para 5563****2832@s.whatsapp.net",
  )

  fila_midia.formatar_conclusao_log(MidiaImagem, msg_com_id)
  |> should.equal("[3A28A] [Imagem] Concluída")

  fila_midia.formatar_conclusao_log(MidiaAudio, msg_com_id)
  |> should.equal("[3A28A] [Áudio] Concluído")

  fila_midia.formatar_conclusao_log(MidiaVideo, msg_sem_id)
  |> should.equal("[Vídeo] Concluído")
}
