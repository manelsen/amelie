// Despacha comandos. Puro — retorna Acao, não executa efeitos.

import core/comando/catalogo.{
  type RecursoToggle, CmdAjuda, CmdBanir, CmdCego, CmdDesbloquear, CmdModelo,
  CmdModo, CmdParear, CmdReset, CmdResetWhatsapp, CmdResumo, CmdSpammers,
  CmdStatus, CmdToggle, RecursoAudio, RecursoDoc, RecursoImagem, RecursoLegenda,
  RecursoVideo,
}
import core/validacao
import dominio/acao.{
  type Acao, AlterarModelo, BanirChat, ConsultarSpammers, ConsultarStatus,
  DesbloquearChat, EnviarResposta, LimparHistorico, ResetarWhatsApp,
  SalvarConfig, SnapshotHistorico, SolicitarPareamento,
}
import dominio/config.{type Config, Config, Curto, Longo}
import dominio/erro.{type Erro}

import dominio/provedor
import gleam/string

pub fn executar(
  nome: String,
  args: String,
  config: Config,
) -> Result(List(Acao), Erro) {
  let normalizado = validacao.normalizar_nome_comando(nome)
  case catalogo.identificar(normalizado) {
    Ok(CmdAjuda) -> Ok(ajuda(config))
    Ok(CmdReset) -> Ok(reset(config))
    Ok(CmdResumo) -> Ok([SnapshotHistorico(config.chat_id)])
    Ok(CmdToggle(recurso)) -> toggle(recurso, args, config)
    Ok(CmdModo(modo)) -> Ok(modo_descricao_cmd(modo, config))
    Ok(CmdCego) -> Ok(cego_cmd(config))
    Ok(CmdModelo) -> Ok(modelo_cmd(args, config))
    Ok(CmdParear) -> Ok([SolicitarPareamento(config.chat_id, args)])
    Ok(CmdStatus) -> Ok([ConsultarStatus(config.chat_id)])
    Ok(CmdResetWhatsapp) -> Ok([ResetarWhatsApp(config.chat_id, args)])
    Ok(CmdBanir) -> Ok([BanirChat(config.chat_id, string.trim(args))])
    Ok(CmdDesbloquear) ->
      Ok([DesbloquearChat(config.chat_id, string.trim(args))])
    Ok(CmdSpammers) -> Ok([ConsultarSpammers(config.chat_id)])
    Error(Nil) -> Error(erro.ErroComandoDesconhecido(normalizado))
  }
}

fn ajuda(cfg: Config) -> List(Acao) {
  let texto =
    "*Amélie — Comandos disponíveis*\n\n"
    <> "`.ajuda` — esta mensagem\n"
    <> "`.resumo` — resumir a conversa e compactar histórico\n"
    <> "`.reset` — resetar histórico e configurações\n"
    <> "`.audio` — alternar transcrição de áudio\n"
    <> "`.imagem` — alternar análise de imagem\n"
    <> "`.video` — alternar análise de vídeo\n"
    <> "`.doc` — alternar análise de documento\n"
    <> "`.legenda` — alternar legenda de vídeo\n"
    <> "`.longo` — usar descrição detalhada\n"
    <> "`.curto` — usar descrição concisa\n"
    <> "`.cego` — modo acessibilidade para deficientes visuais\n"
    <> "`.modelo` — mostrar provedor/modelo atual\n"
    <> "`.modelo provedor/modelo` — alterar provedor e modelo (admin)\n"
    <> "`.parear` — status ou pareamento do WhatsApp (admin)\n"
    <> "`.status` — painel de status e métricas do sistema (admin)\n"
    <> "`.reset_whatsapp` — resetar sessão do WhatsApp (admin)\n"
    <> "`.ban <chat_id>` — banir permanentemente um chat (admin)\n"
    <> "`.unban <chat_id>` — remover quarentena/bloqueio anti-spam (admin)\n"
    <> "`.spammers` — listar spammers recentes e bloqueios (admin)"
  [EnviarResposta(para: cfg.chat_id, corpo: texto)]
}

fn modelo_cmd(args: String, cfg: Config) -> List(Acao) {
  case string.trim(args) {
    "" -> [
      EnviarResposta(
        cfg.chat_id,
        "Provedor atual: `"
          <> provedor.para_string(cfg.provedor)
          <> "`\nModelo atual: `"
          <> cfg.modelo
          <> "`",
      ),
    ]
    spec ->
      case string.split_once(spec, "/") {
        Ok(#(prov_texto, modelo)) -> {
          let prov_limpo = string.trim(prov_texto)
          case provedor.de_string(string.lowercase(prov_limpo)) {
            Ok(prov) -> [
              AlterarModelo(
                chat_id: cfg.chat_id,
                provedor: prov,
                modelo: string.trim(modelo),
              ),
            ]
            Error(Nil) -> [
              EnviarResposta(
                cfg.chat_id,
                "Provedor desconhecido: `"
                  <> prov_limpo
                  <> "`. Use `gemini` ou `openrouter`.",
              ),
            ]
          }
        }
        Error(_) -> [
          EnviarResposta(
            cfg.chat_id,
            "Formato inválido. Use: `.modelo provedor/modelo`\nEx: `.modelo gemini/gemini-2.5-pro`",
          ),
        ]
      }
  }
}

fn reset(cfg: Config) -> List(Acao) {
  [
    SalvarConfig(config.padrao(cfg.chat_id)),
    LimparHistorico(cfg.chat_id),
    EnviarResposta(
      cfg.chat_id,
      "Histórico e configurações resetados. Podemos começar uma nova conversa.",
    ),
  ]
}

fn toggle(
  recurso: RecursoToggle,
  args: String,
  cfg: Config,
) -> Result(List(Acao), Erro) {
  case string.trim(string.lowercase(args)) {
    "on" -> {
      let nova = aplicar_toggle(recurso, True, cfg)
      Ok([
        SalvarConfig(nova),
        EnviarResposta(cfg.chat_id, mensagem_toggle(recurso, True)),
      ])
    }
    "off" -> {
      let nova = aplicar_toggle(recurso, False, cfg)
      Ok([
        SalvarConfig(nova),
        EnviarResposta(cfg.chat_id, mensagem_toggle(recurso, False)),
      ])
    }
    "" -> {
      let atual = estado_recurso(recurso, cfg)
      let nova = aplicar_toggle(recurso, !atual, cfg)
      Ok([
        SalvarConfig(nova),
        EnviarResposta(cfg.chat_id, mensagem_toggle(recurso, !atual)),
      ])
    }
    outro ->
      Error(erro.ErroValidacao(
        nome_recurso(recurso),
        "valor inválido: " <> outro <> ". Use on ou off.",
      ))
  }
}

fn modo_descricao_cmd(modo: config.ModoDescricao, cfg: Config) -> List(Acao) {
  let nova = Config(..cfg, modo_descricao: modo)
  let label = config.modo_para_string(modo)
  [
    SalvarConfig(nova),
    EnviarResposta(cfg.chat_id, "Modo de descrição: " <> label <> "."),
  ]
}

fn cego_cmd(cfg: Config) -> List(Acao) {
  case cfg.modo_descricao {
    Longo -> {
      let nova = Config(..cfg, modo_descricao: Curto)
      [
        SalvarConfig(nova),
        EnviarResposta(cfg.chat_id, "Modo acessibilidade desativado."),
      ]
    }
    _ -> {
      let nova = Config(..cfg, imagem_ativo: True, modo_descricao: Longo)
      [
        SalvarConfig(nova),
        EnviarResposta(
          cfg.chat_id,
          "Modo acessibilidade ativado:\n"
            <> "- Análise de imagens: ativada\n"
            <> "- Modo de descrição: longo",
        ),
      ]
    }
  }
}

fn nome_recurso(recurso: RecursoToggle) -> String {
  case recurso {
    RecursoAudio -> "audio"
    RecursoImagem -> "imagem"
    RecursoVideo -> "video"
    RecursoDoc -> "doc"
    RecursoLegenda -> "legenda"
  }
}

fn aplicar_toggle(recurso: RecursoToggle, valor: Bool, cfg: Config) -> Config {
  case recurso {
    RecursoAudio -> Config(..cfg, audio_ativo: valor)
    RecursoImagem -> Config(..cfg, imagem_ativo: valor)
    RecursoVideo -> Config(..cfg, video_ativo: valor)
    RecursoDoc -> Config(..cfg, doc_ativo: valor)
    RecursoLegenda -> Config(..cfg, legenda_ativo: valor)
  }
}

fn estado_recurso(recurso: RecursoToggle, cfg: Config) -> Bool {
  case recurso {
    RecursoAudio -> cfg.audio_ativo
    RecursoImagem -> cfg.imagem_ativo
    RecursoVideo -> cfg.video_ativo
    RecursoDoc -> cfg.doc_ativo
    RecursoLegenda -> cfg.legenda_ativo
  }
}

fn mensagem_toggle(recurso: RecursoToggle, ativo: Bool) -> String {
  case recurso, ativo {
    RecursoLegenda, True -> "Legenda ativada."
    RecursoLegenda, False -> "Legenda desativada."
    _, True -> nome_recurso(recurso) <> " ativado."
    _, False -> nome_recurso(recurso) <> " desativado."
  }
}
