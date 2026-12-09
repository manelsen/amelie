// Ações sobre a conversa: histórico, resumo, mídia e modelo.

import core/acessibilidade
import core/anti_spam as core_anti_spam
import core/privacidade
import core/prompt/montador
import core/recusa_conteudo
import dominio/acao
import dominio/config.{type Config}
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/mensagem.{type Mensagem}
import dominio/provedor.{type Provedor}
import dominio/provedores_config
import dominio/transacao.{RespostaTexto}
import gleam/bool
import gleam/list
import gleam/option
import gleam/result
import logging
import shell/anti_spam
import shell/despachante_ia
import shell/fila_midia
import shell/sistema
import shell/tratador/base.{
  type Portas, avisar, entregar, extrair_trace_id, responder,
}
import shell/tratador/respostas_ia

const prompt_resumo =
  "Resuma esta conversa de forma concisa e acessível, destacando os pontos principais, decisões e tópicos discutidos:\n\n"

pub fn limpar_historico(
  chat_id: IdChat,
  cfg: Config,
  portas: Portas,
) -> Result(Nil, Erro) {
  case portas.video_contexto.remover(chat_id) {
    Ok(option.Some(uri)) ->
      respostas_ia.apagar_video_no_provedor(uri, cfg, portas)
    _ -> Nil
  }
  portas.historico.limpar(chat_id)
}

pub fn formatar_enfileiramento_log(
  tipo: acao.TipoMidia,
  msg: Mensagem,
) -> String {
  "["
  <> extrair_trace_id(msg)
  <> "] ["
  <> fila_midia.rotulo_log(tipo)
  <> "] Em processamento"
}

pub fn enfileirar_midia(
  chat_id: IdChat,
  tipo: acao.TipoMidia,
  msg: Mensagem,
  cfg: Config,
  atrasada: Bool,
  portas: Portas,
) -> Result(Nil, Erro) {
  logging.log(logging.Info, formatar_enfileiramento_log(tipo, msg))
  // O turno do usuário é gravado pela fila_midia, junto com a resposta,
  // só quando a descrição dá certo.
  let ia_porta =
    despachante_ia.como_porta(despachante_ia.DespachanteIAPorta(
      despachante: portas.despachante_ia,
      provedor: cfg.provedor,
      modelo: cfg.modelo,
    ))
  fila_midia.enfileirar(
    portas.fila,
    chat_id,
    msg,
    tipo,
    fila_midia.Contexto(
      cfg:,
      ia: ia_porta,
      mensageiro: portas.mensageiro,
      transacoes: portas.transacoes,
      historico: portas.historico,
      video_contexto: portas.video_contexto,
      metricas: portas.metricas,
      ao_recusar: fn(m) { registrar_recusa_midia(m, portas) },
      atrasada:,
    ),
  )
}

fn registrar_recusa_midia(
  msg: Mensagem,
  portas: Portas,
) -> option.Option(String) {
  case
    anti_spam.registrar_recusa(portas.anti_spam, msg.chat_id, msg.remetente)
  {
    core_anti_spam.AvisoLimite(motivo, nivel) -> {
      let tel = core_anti_spam.extrair_telefone(msg.remetente)
      portas.spammers.registrar(
        msg.chat_id,
        msg.remetente,
        tel,
        "Recusa de conteúdo",
        nivel,
      )
      |> sistema.registrar_falha("Falha ao registrar incidente de conduta")
      option.Some(motivo)
    }
    core_anti_spam.Silenciado(notificar_admin) -> {
      let tel = core_anti_spam.extrair_telefone(msg.remetente)
      portas.spammers.registrar(
        msg.chat_id,
        msg.remetente,
        tel,
        "Quarentena / Blackhole",
        3,
      )
      |> sistema.registrar_falha("Falha ao registrar incidente de conduta")
      case notificar_admin, sistema.admin_chat_id() {
        option.Some(alerta), option.Some(admin) -> {
          let _ = avisar(admin, alerta, portas)
          Nil
        }
        _, _ -> Nil
      }
      option.None
    }
    _ -> option.Some(recusa_conteudo.mensagem_usuario)
  }
}

pub fn resumir_historico(
  chat_id: IdChat,
  cfg: Config,
  portas: Portas,
) -> Result(Nil, Erro) {
  logging.log(
    logging.Info,
    "Fazendo snapshot e resumo do histórico do chat "
      <> privacidade.mascarar(chat_id),
  )
  use hist <- result.try(portas.historico.obter(chat_id))
  let turnos = list.length(hist)
  use <- bool.lazy_guard(turnos < 2, fn() {
    responder(
      chat_id,
      "Ainda não há mensagens suficientes no histórico para gerar um resumo.",
      portas,
    )
  })

  use resumo <- result.try(despachante_ia.gerar_texto(
    portas.despachante_ia,
    option.None,
    prompt_resumo <> montador.formatar_conversa(hist),
    [],
    cfg.provedor,
    cfg.modelo,
  ))
  let resumo_limpo = acessibilidade.sanitizar_saida_voz(resumo)

  // Compacta no banco se houver 10 ou mais turnos acumulados
  use _ <- result.try(case turnos >= 10 {
    True -> {
      use _ <- result.try(portas.historico.limpar(chat_id))
      portas.historico.adicionar(chat_id, [
        mensagem.TurnoUsuario("Contexto anterior resumido: " <> resumo_limpo),
      ])
    }
    False -> Ok(Nil)
  })

  responder(chat_id, "📝 *Resumo da conversa:*\n\n" <> resumo_limpo, portas)
}

pub fn alterar_modelo(
  chat_id: IdChat,
  prov: Provedor,
  modelo: String,
  msg: Mensagem,
  cfg: Config,
  portas: Portas,
) -> Result(Nil, Erro) {
  case
    provedores_config.validar_modelo_provedor(
      portas.provedores_config,
      prov,
      modelo,
    )
  {
    Ok(Nil) -> {
      let nova = config.Config(..cfg, provedor: prov, modelo: modelo)
      use _ <- result.try(portas.config.salvar(nova))
      entregar(
        chat_id,
        RespostaTexto,
        "Modelo alterado: `"
          <> provedor.para_string(prov)
          <> "/"
          <> modelo
          <> "`",
        msg,
        portas,
      )
    }
    Error(e) ->
      entregar(chat_id, RespostaTexto, "❌ " <> erro.descricao(e), msg, portas)
  }
}
