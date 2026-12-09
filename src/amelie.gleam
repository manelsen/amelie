import adaptadores/armazenamento_sqlite
import adaptadores/config_sqlite
import adaptadores/gemini_http
import adaptadores/historico_sqlite
import adaptadores/openrouter_http
import adaptadores/roteador_mensageiro
import adaptadores/spammer_sqlite
import adaptadores/sqlite_aux
import adaptadores/telegram_http
import adaptadores/telegram_webhook
import adaptadores/transacao_sqlite
import adaptadores/usuario_sqlite
import adaptadores/video_contexto_sqlite
import adaptadores/whatsmeow_http
import adaptadores/whatsmeow_webhook
import dominio/id_chat.{type IdChat}
import dominio/provedores_config
import gleam/bytes_tree
import gleam/http/request.{type Request}
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import mist.{type Connection, type ResponseData}
import portas/armazenamento_porta.{type ArmazenamentoPorta}
import portas/mensageiro_porta.{type MensageiroPorta}
import portas/ponte_porta
import portas/telegram_porta.{type TelegramPorta}
import shell/arvore_supervisao
import shell/ator_vivo
import shell/avisos_ponte
import shell/despachante_ia
import shell/fila_atrasadas.{type FilaAtrasadas}
import shell/ia_resiliente
import shell/receptor_telegram.{type PollerTelegram}
import shell/receptor_whatsapp
import shell/saude
import shell/seguranca_http
import shell/sistema
import shell/tratador/base.{type Portas, Portas}
import simplifile

import dot_env
import logging

pub fn garantir_aplicacoes_iniciadas() -> Nil {
  sistema.garantir_aplicacoes_iniciadas()
}

fn medir_disco_mb(db_path: String, media_dir: String) -> Int {
  let do_banco =
    tamanho_arquivo(db_path)
    + tamanho_arquivo(db_path <> "-wal")
    + tamanho_arquivo(db_path <> "-shm")
  let do_spool = case simplifile.get_files(media_dir) {
    Ok(arquivos) ->
      list.fold(arquivos, 0, fn(total, caminho) {
        total + tamanho_arquivo(caminho)
      })
    Error(_) -> 0
  }
  { do_banco + do_spool } / 1024 / 1024
}

fn tamanho_arquivo(caminho: String) -> Int {
  case simplifile.file_info(caminho) {
    Ok(info) -> info.size
    Error(_) -> 0
  }
}

pub fn main() {
  dot_env.new()
  |> dot_env.load

  logging.configure()
  logging.set_level(
    sistema.parsear_nivel_log(sistema.ler_env_ou("LOG_LEVEL", "info")),
  )
  garantir_aplicacoes_iniciadas()
  sistema.instalar_tratador_sinais()

  let bridge_token = seguranca_http.token_ponte()
  let assert True = string.byte_size(bridge_token) >= 32
    as "Defina BRIDGE_TOKEN com pelo menos 32 caracteres aleatórios"

  let gemini_api_key = sistema.ler_env_ou("GEMINI_API_KEY", "")
  let openrouter_api_key = sistema.ler_env_ou("OPENROUTER_API_KEY", "")
  let telegram_bot_token =
    sistema.ler_env_ou("TELEGRAM_BOT_TOKEN", "") |> string.trim
  let telegram_secret_token = sistema.ler_env_ou("TELEGRAM_SECRET_TOKEN", "")
  let telegram_admin_chat_id = sistema.admin_chat_id()

  let url_ponte = sistema.url_ponte()
  let db_path = sistema.ler_env_ou("DB_PATH", "./db/amelie.sqlite")
  let port_str = sistema.ler_env_ou("PORT", "4000")
  let offline_retry_interval_str =
    sistema.ler_env_ou("OFFLINE_RETRY_INTERVAL_MS", "30000")
  let port =
    int.parse(port_str)
    |> result.unwrap(or: 4000)
  let offline_retry_interval_ms =
    int.parse(offline_retry_interval_str)
    |> result.unwrap(or: 30_000)
  let manutencao_intervalo_str =
    sistema.ler_env_ou("MANUTENCAO_INTERVALO_MS", "3600000")
  let manutencao_intervalo_ms =
    int.parse(manutencao_intervalo_str)
    |> result.unwrap(or: 3_600_000)

  let provedores_config =
    simplifile.read("./config/providers.yaml")
    |> result.replace_error(Nil)
    |> result.try(fn(texto) {
      provedores_config.parsear(texto) |> result.replace_error(Nil)
    })
    |> result.unwrap(provedores_config.padrao())

  let conns =
    sqlite_aux.abrir_par(db_path)
    |> result.lazy_unwrap(fn() {
      panic as "falha ao abrir ou configurar conexões SQLite"
    })
  let armazenamento = armazenamento_sqlite.criar_par(conns)
  let assert Ok(Nil) = armazenamento.verificar()
    as "falha ao verificar saúde inicial do SQLite"

  let config_p = config_sqlite.criar_par(conns)
  let historico_p = historico_sqlite.criar_par(conns)
  let usuarios_p = usuario_sqlite.criar_par(conns)
  let transacoes_p = transacao_sqlite.criar_par(conns)
  let spammers_p = spammer_sqlite.criar_par(conns)
  let video_contexto_p = video_contexto_sqlite.criar_par(conns)
  let conexao_ponte =
    whatsmeow_http.Conexao(url: url_ponte, token: bridge_token)
  let whatsapp = whatsmeow_http.criar(conexao_ponte)
  let telegram = telegram_http.criar(telegram_bot_token)
  let mensageiro = roteador_mensageiro.criar(whatsapp, telegram)
  let ponte = whatsmeow_http.criar_ponte(conexao_ponte)
  let gemini_base = gemini_http.criar(gemini_api_key)

  // O admin recebe os avisos (ponte, provedores de IA, anti-spam) pelo
  // Telegram; sem bot, não há a quem avisar.
  let admin_avisos = case telegram_bot_token {
    "" -> option.None
    _ -> telegram_admin_chat_id
  }

  // Uma TelegramPorta só, para o long polling e para o webhook.
  let telegram_api = telegram_http.criar_api(telegram_bot_token)

  let montar_portas = fn(procs: arvore_supervisao.ProcessosSupervisionados) {
    let gemini_ia =
      gemini_base
      |> ia_resiliente.envolver(procs.cb_gemini, procs.cache_gemini)
    let openrouter_ia =
      openrouter_http.criar(openrouter_api_key)
      |> ia_resiliente.envolver(procs.cb_openrouter, procs.cache_openrouter)
    let despachante =
      despachante_ia.DespachanteIA(gemini: gemini_ia, openrouter: openrouter_ia)
    Portas(
      mensageiro: mensageiro,
      despachante_ia: despachante,
      config: config_p,
      historico: historico_p,
      fila: procs.fila,
      metricas: procs.metricas,
      usuarios: usuarios_p,
      transacoes: transacoes_p,
      provedores_config: provedores_config,
      anti_spam: procs.anti_spam,
      spammers: spammers_p,
      video_contexto: video_contexto_p,
      ponte: ponte,
    )
  }

  let montar_poller = case telegram_bot_token {
    "" -> None
    _ ->
      Some(fn(procs) {
        receptor_telegram.ConfigPoller(
          api: telegram_api,
          portas: montar_portas(procs),
          atrasadas: procs.fila_atrasadas,
        )
      })
  }

  let media_dir = sistema.ler_env_ou("MEDIA_TEMP_DIR", "/tmp/amelie-media")
  let #(supervisor_pid, procs) =
    arvore_supervisao.iniciar_aplicacao_com_controle(
      transacoes_p,
      mensageiro,
      ponte,
      video_contexto_p,
      gemini_base.deletar_arquivo,
      manutencao_intervalo_ms,
      Some(offline_retry_interval_ms),
      admin_avisos,
      montar_poller,
      fn() { medir_disco_mb(db_path, media_dir) },
      fn() { spammers_p.listar_banidos() |> result.unwrap([]) },
    )
    |> result.lazy_unwrap(fn() {
      panic as "falha ao iniciar árvore de supervisão de processos de suporte"
    })

  let portas = montar_portas(procs)

  let rotas =
    criar_rotas_com_poller(
      portas: portas,
      atrasadas: procs.fila_atrasadas,
      armazenamento: armazenamento,
      telegram_secret: telegram_secret_token,
      telegram_api: telegram_api,
      telegram_ativo: telegram_bot_token != "",
      admin_avisos: admin_avisos,
      bridge_token: bridge_token,
      poller_telegram: procs.poller_telegram,
    )

  let assert Ok(servidor) =
    mist.new(fn(req) { tratar_requisicao(req, rotas) })
    |> mist.port(port)
    |> mist.bind("0.0.0.0")
    |> mist.start

  let sinal = sistema.aguardar_sinal_encerramento()
  logging.log(logging.Info, "Encerrando Amélie (" <> sinal <> ")...")
  let _ = sistema.encerrar_processo(servidor.pid, 5000)
  let _ = sistema.encerrar_processo(supervisor_pid, 10_000)
  sistema.parar_clientes_http()
  logging.log(logging.Info, "Amélie encerrada")
  sistema.encerrar_vm()
}

// ---------------------------------------------------------------------------
// HTTP handlers
// ---------------------------------------------------------------------------

/// O que o roteador HTTP precisa, montado uma vez no `main`.
pub opaque type Rotas {
  Rotas(
    portas: Portas,
    atrasadas: FilaAtrasadas,
    armazenamento: ArmazenamentoPorta,
    telegram_secret: String,
    telegram_api: TelegramPorta,
    telegram_ativo: Bool,
    admin_avisos: Option(IdChat),
    bridge_token: String,
    poller_telegram: Option(PollerTelegram),
  )
}

pub fn criar_rotas(
  portas portas: Portas,
  atrasadas atrasadas: FilaAtrasadas,
  armazenamento armazenamento: ArmazenamentoPorta,
  telegram_secret telegram_secret: String,
  telegram_api telegram_api: TelegramPorta,
  telegram_ativo telegram_ativo: Bool,
  admin_avisos admin_avisos: Option(IdChat),
  bridge_token bridge_token: String,
) -> Rotas {
  criar_rotas_com_poller(
    portas:,
    atrasadas:,
    armazenamento:,
    telegram_secret:,
    telegram_api:,
    telegram_ativo:,
    admin_avisos:,
    bridge_token:,
    poller_telegram: None,
  )
}

pub fn criar_rotas_com_poller(
  portas portas: Portas,
  atrasadas atrasadas: FilaAtrasadas,
  armazenamento armazenamento: ArmazenamentoPorta,
  telegram_secret telegram_secret: String,
  telegram_api telegram_api: TelegramPorta,
  telegram_ativo telegram_ativo: Bool,
  admin_avisos admin_avisos: Option(IdChat),
  bridge_token bridge_token: String,
  poller_telegram poller_telegram: Option(PollerTelegram),
) -> Rotas {
  Rotas(
    portas:,
    atrasadas:,
    armazenamento:,
    telegram_secret:,
    telegram_api:,
    telegram_ativo:,
    admin_avisos:,
    bridge_token:,
    poller_telegram:,
  )
}

pub fn tratar_requisicao(
  req: Request(Connection),
  rotas: Rotas,
) -> response.Response(ResponseData) {
  let Rotas(
    portas:,
    atrasadas:,
    armazenamento:,
    telegram_secret:,
    telegram_api:,
    telegram_ativo:,
    admin_avisos:,
    bridge_token:,
    poller_telegram:,
  ) = rotas
  case req.path {
    "/webhook" ->
      proteger_webhook(req, ponte_porta.cabecalho_token, bridge_token, fn(req) {
        tratar_webhook(req, portas, atrasadas)
      })
    "/webhook/telegram" ->
      tratar_webhook_telegram(
        req,
        portas,
        atrasadas,
        telegram_secret,
        telegram_api,
      )
    "/webhook/bridge-event" ->
      proteger_webhook(req, ponte_porta.cabecalho_token, bridge_token, fn(req) {
        tratar_evento_ponte(req, portas.mensageiro, portas.ponte, admin_avisos)
      })
    "/health" -> {
      let detalhada =
        seguranca_http.autorizado(
          req,
          ponte_porta.cabecalho_token,
          bridge_token,
        )
      let poller_saudavel = case poller_telegram {
        Some(poller) -> ator_vivo.esta_vivo(poller)
        None -> !telegram_ativo
      }
      let #(codigo, corpo) = case detalhada {
        True ->
          saude.detalhada_com_poller(
            armazenamento,
            portas.ponte,
            telegram_ativo,
            poller_saudavel,
          )
        False -> saude.publica(armazenamento, portas.ponte)
      }
      resposta_json(codigo, corpo)
    }
    _ -> resposta_json(404, "{\"error\":\"not found\"}")
  }
}

fn proteger_webhook(
  req: Request(Connection),
  cabecalho: String,
  segredo: String,
  handler: fn(Request(Connection)) -> response.Response(ResponseData),
) -> response.Response(ResponseData) {
  case seguranca_http.autorizar_webhook(req, cabecalho, segredo) {
    Ok(_) -> handler(req)
    Error(status) -> resposta_json(status, "{\"error\":\"request rejected\"}")
  }
}

fn tratar_evento_ponte(
  req: Request(Connection),
  mensageiro: MensageiroPorta,
  ponte: ponte_porta.PontePorta,
  admin: Option(IdChat),
) -> response.Response(ResponseData) {
  case mist.read_body(req, 1024 * 1024) {
    Error(_) -> resposta_json(400, "{\"error\":\"failed to read body\"}")
    Ok(req_with_body) -> {
      case whatsmeow_webhook.decodificar_evento(req_with_body.body) {
        Error(_) -> resposta_json(400, "{\"error\":\"invalid payload\"}")
        Ok(evt) -> {
          case evt {
            ponte_porta.WhatsappVoltou ->
              case ponte.checar_status() {
                Ok(ponte_porta.StatusPonte(True, True, Some(tel))) ->
                  sistema.definir_telefone_sessao(tel)
                _ -> Nil
              }
            _ -> Nil
          }
          // Falha no envio vira 502: a ponte tenta de novo.
          case avisos_ponte.avisar(evt, mensageiro, admin) {
            Ok(Nil) -> resposta_json(200, "{\"ok\":true}")
            Error(_) ->
              resposta_json(502, "{\"error\":\"telegram send failed\"}")
          }
        }
      }
    }
  }
}

fn tratar_webhook_telegram(
  req: Request(Connection),
  portas: Portas,
  atrasadas: FilaAtrasadas,
  secret_token: String,
  api: TelegramPorta,
) -> response.Response(ResponseData) {
  proteger_webhook(
    req,
    "x-telegram-bot-api-secret-token",
    secret_token,
    fn(req) { processar_corpo_telegram(req, portas, atrasadas, api) },
  )
}

fn processar_corpo_telegram(
  req: Request(Connection),
  portas: Portas,
  atrasadas: FilaAtrasadas,
  api: TelegramPorta,
) -> response.Response(ResponseData) {
  case mist.read_body(req, 1024 * 1024) {
    Error(_) -> resposta_json(400, "{\"error\":\"failed to read body\"}")
    Ok(req_with_body) ->
      case telegram_webhook.parsear_evento(req_with_body.body) {
        Error(_) ->
          resposta_json(400, "{\"error\":\"invalid telegram payload\"}")
        Ok(telegram_porta.EventoIgnorado(_)) ->
          resposta_json(200, "{\"ok\":true,\"ignored\":true}")
        Ok(evento) -> {
          receptor_telegram.despachar_evento(evento, api, portas, atrasadas)
          resposta_json(200, "{\"ok\":true}")
        }
      }
  }
}

fn tratar_webhook(
  req: Request(Connection),
  portas: Portas,
  atrasadas: FilaAtrasadas,
) -> response.Response(ResponseData) {
  case mist.read_body(req, 20 * 1024 * 1024) {
    Error(_) -> resposta_json(400, "{\"error\":\"failed to read body\"}")
    Ok(req_with_body) ->
      case whatsmeow_webhook.decodificar_webhook(req_with_body.body) {
        Error(_) -> resposta_json(400, "{\"error\":\"invalid payload\"}")
        Ok(webhook) -> {
          receptor_whatsapp.despachar(webhook, portas, atrasadas)
          resposta_json(202, "{\"ok\":true}")
        }
      }
  }
}

fn resposta_json(status: Int, body: String) -> response.Response(ResponseData) {
  response.new(status)
  |> response.set_header("content-type", "application/json")
  |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
}
