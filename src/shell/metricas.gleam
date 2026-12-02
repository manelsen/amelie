// Métricas simples via OTP actor.
// Conta mensagens processadas, erros, e mídia por tipo.
// Também guarda, em memória, um histórico curto de memória e disco para
// responder pico/vale no painel administrativo.

import dominio/acao.{
  type TipoMidia, MidiaAudio, MidiaDocumento, MidiaImagem, MidiaSticker,
  MidiaVideo,
}
import gleam/erlang/process.{type Subject}
import gleam/erlang/reference.{type Reference}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import shell/ator_vivo
import shell/sistema
import simplifile

pub type Metricas =
  Subject(MensagemMetrica)

pub type MensagemMetrica {
  Incrementar(tipo: TipoContador)
  Consultar(resposta: Subject(Estado))
  ConsultarResumo(resposta: Subject(Resumo))
  /// Tick do amostrador. A marca descarta timers de encarnações anteriores
  /// do ator, como em `shell/manutencao`.
  Amostrar(marca: Reference)
}

pub type TipoContador {
  MensagensProcessadas
  Erros
  MidiaPorTipo(TipoMidia)
}

pub type Estado {
  Estado(
    mensagens: Int,
    erros: Int,
    imagens: Int,
    audios: Int,
    videos: Int,
    documentos: Int,
    stickers: Int,
  )
}

pub type Amostra {
  Amostra(mem_mb: Int, disco_mb: Int)
}

pub type Resumo {
  Resumo(
    amostras: Int,
    mem_pico_mb: Int,
    mem_vale_mb: Int,
    disco_pico_mb: Int,
    disco_vale_mb: Int,
  )
}

/// 5 minutos: 288 amostras cobrem 24 horas.
pub const intervalo_amostragem_padrao_ms = 300_000

const max_amostras = 288

type EstadoAtor {
  EstadoAtor(
    contadores: Estado,
    amostras: List(Amostra),
    tick_esperado: Reference,
  )
}

fn estado_inicial() -> Estado {
  Estado(
    mensagens: 0,
    erros: 0,
    imagens: 0,
    audios: 0,
    videos: 0,
    documentos: 0,
    stickers: 0,
  )
}

fn estado_ator_inicial(tick: Reference) -> EstadoAtor {
  EstadoAtor(contadores: estado_inicial(), amostras: [], tick_esperado: tick)
}

pub fn iniciar() -> Result(Metricas, actor.StartError) {
  iniciar_actor(None)
  |> result.map(fn(started) { started.data })
}

pub fn iniciar_actor(
  name: Option(process.Name(MensagemMetrica)),
) -> Result(actor.Started(Metricas), actor.StartError) {
  iniciar_actor_com_intervalo(name, intervalo_amostragem_padrao_ms)
}

pub fn iniciar_actor_com_intervalo(
  name: Option(process.Name(MensagemMetrica)),
  intervalo_ms: Int,
) -> Result(actor.Started(Metricas), actor.StartError) {
  let marca = reference.new()
  let builder =
    actor.new(estado_ator_inicial(marca))
    |> actor.on_message(fn(state, msg) {
      tratar(state, msg, name, intervalo_ms)
    })

  let builder = case name {
    Some(n) -> actor.named(builder, n)
    None -> builder
  }

  case actor.start(builder) {
    Ok(started) -> {
      // Sem nome não há para onde reagendar; `iniciar()` e os fakes não
      // precisam de histórico, e `ConsultarResumo` ainda lê o instante atual.
      case name {
        Some(n) -> {
          process.send_after(process.named_subject(n), 0, Amostrar(marca))
          Nil
        }
        None -> Nil
      }
      Ok(started)
    }
    Error(err) -> Error(err)
  }
}

pub fn supervisionado(
  name: process.Name(MensagemMetrica),
) -> supervision.ChildSpecification(Metricas) {
  supervision.worker(fn() { iniciar_actor(Some(name)) })
}

fn tratar(
  estado: EstadoAtor,
  msg: MensagemMetrica,
  nome: Option(process.Name(MensagemMetrica)),
  intervalo_ms: Int,
) -> actor.Next(EstadoAtor, MensagemMetrica) {
  case msg {
    Incrementar(tipo) ->
      actor.continue(
        EstadoAtor(..estado, contadores: incrementar(estado.contadores, tipo)),
      )
    Consultar(resposta) -> {
      process.send(resposta, estado.contadores)
      actor.continue(estado)
    }
    ConsultarResumo(resposta) -> {
      // Inclui a leitura atual: o painel não fica zerado até o primeiro tick.
      let amostras =
        list.take([amostra_atual(), ..estado.amostras], max_amostras)
      process.send(resposta, calcular_resumo(amostras))
      actor.continue(estado)
    }
    Amostrar(marca) if marca == estado.tick_esperado -> {
      let proxima = reference.new()
      case nome {
        Some(n) -> {
          process.send_after(
            process.named_subject(n),
            intervalo_ms,
            Amostrar(proxima),
          )
          Nil
        }
        None -> Nil
      }
      actor.continue(
        EstadoAtor(
          ..estado,
          amostras: list.take(
            [amostra_atual(), ..estado.amostras],
            max_amostras,
          ),
          tick_esperado: proxima,
        ),
      )
    }
    // Timer de uma encarnação anterior do ator: ignora, sem reagendar.
    Amostrar(_) -> actor.continue(estado)
  }
}

/// Contar é acessório: com o ator reiniciando, o nome fica sem dono por um
/// instante, e `process.send` a um nome sem dono gera panic, que derrubaria
/// quem conta (a fila de mídia, o tratador). O nome é resolvido uma vez só e
/// a mensagem vai ao processo encontrado: se ele morrer nesse meio-tempo, o
/// envio a um processo morto não falha. Sem dono, a contagem se perde.
pub fn registrar(metricas: Metricas, tipo: TipoContador) -> Nil {
  let _ = ator_vivo.enviar(metricas, Incrementar(tipo))
  Nil
}

pub fn consultar(metricas: Metricas) -> Estado {
  let resposta = process.new_subject()
  process.send(metricas, Consultar(resposta))
  case process.receive(resposta, 5000) {
    Ok(estado) -> estado
    Error(_) -> estado_inicial()
  }
}

pub fn consultar_resumo(metricas: Metricas) -> Resumo {
  let resposta = process.new_subject()
  process.send(metricas, ConsultarResumo(resposta))
  case process.receive(resposta, 5000) {
    Ok(resumo) -> resumo
    Error(_) -> calcular_resumo([])
  }
}

pub fn calcular_resumo(amostras: List(Amostra)) -> Resumo {
  case amostras {
    [] ->
      Resumo(
        amostras: 0,
        mem_pico_mb: 0,
        mem_vale_mb: 0,
        disco_pico_mb: 0,
        disco_vale_mb: 0,
      )
    [primeira, ..resto] ->
      list.fold(
        resto,
        Resumo(
          amostras: 1,
          mem_pico_mb: primeira.mem_mb,
          mem_vale_mb: primeira.mem_mb,
          disco_pico_mb: primeira.disco_mb,
          disco_vale_mb: primeira.disco_mb,
        ),
        fn(resumo, amostra) {
          Resumo(
            amostras: resumo.amostras + 1,
            mem_pico_mb: int.max(resumo.mem_pico_mb, amostra.mem_mb),
            mem_vale_mb: int.min(resumo.mem_vale_mb, amostra.mem_mb),
            disco_pico_mb: int.max(resumo.disco_pico_mb, amostra.disco_mb),
            disco_vale_mb: int.min(resumo.disco_vale_mb, amostra.disco_mb),
          )
        },
      )
  }
}

pub fn formatar(estado: Estado) -> String {
  "*Métricas*\n\n"
  <> "Mensagens processadas: `"
  <> int.to_string(estado.mensagens)
  <> "`\n"
  <> "Erros: `"
  <> int.to_string(estado.erros)
  <> "`\n\n"
  <> "*Mídia processada:*\n"
  <> "- Imagens: `"
  <> int.to_string(estado.imagens)
  <> "`\n"
  <> "- Áudios: `"
  <> int.to_string(estado.audios)
  <> "`\n"
  <> "- Vídeos: `"
  <> int.to_string(estado.videos)
  <> "`\n"
  <> "- Documentos: `"
  <> int.to_string(estado.documentos)
  <> "`\n"
  <> "- Stickers: `"
  <> int.to_string(estado.stickers)
  <> "`\n\n"
  <> "*BEAM:*\n"
  <> "- Memória total: `"
  <> int.to_string(memoria_total_mb())
  <> " MB`\n"
  <> "- Memória processos: `"
  <> int.to_string(memoria_processos_mb())
  <> " MB`\n"
  <> "- Processos ativos: `"
  <> int.to_string(contagem_processos())
  <> "`"
}

@external(erlang, "amelie_ffi", "memoria_total_mb")
pub fn memoria_total_mb() -> Int

@external(erlang, "amelie_ffi", "memoria_processos_mb")
pub fn memoria_processos_mb() -> Int

@external(erlang, "amelie_ffi", "contagem_processos")
pub fn contagem_processos() -> Int

fn incrementar(state: Estado, tipo: TipoContador) -> Estado {
  case tipo {
    MensagensProcessadas -> Estado(..state, mensagens: state.mensagens + 1)
    Erros -> Estado(..state, erros: state.erros + 1)
    MidiaPorTipo(MidiaImagem) -> Estado(..state, imagens: state.imagens + 1)
    MidiaPorTipo(MidiaAudio) -> Estado(..state, audios: state.audios + 1)
    MidiaPorTipo(MidiaVideo) -> Estado(..state, videos: state.videos + 1)
    MidiaPorTipo(MidiaDocumento) ->
      Estado(..state, documentos: state.documentos + 1)
    MidiaPorTipo(MidiaSticker) -> Estado(..state, stickers: state.stickers + 1)
  }
}

const db_path_padrao = "./db/amelie.sqlite"

const media_dir_padrao = "/tmp/amelie-media"

fn amostra_atual() -> Amostra {
  Amostra(mem_mb: memoria_total_mb(), disco_mb: disco_mb())
}

/// Footprint da Amélie no disco: banco (com WAL/SHM) mais o spool de mídia.
fn disco_mb() -> Int {
  let db = sistema.ler_env_ou("DB_PATH", db_path_padrao)
  let do_banco =
    tamanho_arquivo(db)
    + tamanho_arquivo(db <> "-wal")
    + tamanho_arquivo(db <> "-shm")
  let do_spool = case
    simplifile.get_files(sistema.ler_env_ou("MEDIA_TEMP_DIR", media_dir_padrao))
  {
    Ok(arquivos) ->
      list.fold(arquivos, 0, fn(total, caminho) {
        total + tamanho_arquivo(caminho)
      })
    Error(_) -> 0
  }
  let total = do_banco + do_spool
  total / 1024 / 1024
}

fn tamanho_arquivo(caminho: String) -> Int {
  case simplifile.file_info(caminho) {
    Ok(info) -> info.size
    Error(_) -> 0
  }
}
