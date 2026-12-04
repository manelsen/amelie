// Métricas simples via OTP actor.
// Conta mensagens processadas, erros, e mídia por tipo.
// Também guarda, em memória, um histórico curto de memória e disco para
// responder pico/vale no painel administrativo.

import core/metricas_resumo
import gleam/erlang/process.{type Subject}
import gleam/erlang/reference.{type Reference}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import shell/ator_vivo
import shell/sistema

pub type Metricas =
  Subject(MensagemMetrica)

pub opaque type MensagemMetrica {
  Incrementar(tipo: TipoContador)
  Consultar(resposta: Subject(Estado))
  ConsultarResumo(resposta: Subject(Resumo))
  /// Tick do amostrador. A marca descarta timers de encarnações anteriores
  /// do ator, como em `shell/manutencao`.
  Amostrar(marca: Reference)
}

pub type TipoContador =
  metricas_resumo.TipoContador

pub type Estado =
  metricas_resumo.Estado

pub type Amostra =
  metricas_resumo.Amostra

pub type Resumo =
  metricas_resumo.Resumo

/// 5 minutos: 288 amostras cobrem 24 horas.
pub const intervalo_amostragem_padrao_ms = 300_000

const max_amostras = 288

type EstadoAtor {
  EstadoAtor(
    contadores: Estado,
    amostras: List(Amostra),
    tick_esperado: Reference,
    medir_disco_mb: fn() -> Int,
  )
}

fn estado_ator_inicial(
  tick: Reference,
  medir_disco_mb: fn() -> Int,
) -> EstadoAtor {
  EstadoAtor(
    contadores: metricas_resumo.estado_inicial(),
    amostras: [],
    tick_esperado: tick,
    medir_disco_mb: medir_disco_mb,
  )
}

pub fn iniciar() -> Result(Metricas, actor.StartError) {
  iniciar_actor(None)
  |> result.map(fn(started) { started.data })
}

pub fn iniciar_actor(
  name: Option(process.Name(MensagemMetrica)),
) -> Result(actor.Started(Metricas), actor.StartError) {
  iniciar_actor_completo(name, intervalo_amostragem_padrao_ms, fn() { 0 })
}

pub fn iniciar_actor_completo(
  name: Option(process.Name(MensagemMetrica)),
  intervalo_ms: Int,
  medir_disco_mb: fn() -> Int,
) -> Result(actor.Started(Metricas), actor.StartError) {
  let marca = reference.new()
  case
    ator_vivo.iniciar_ator(
      estado_ator_inicial(marca, medir_disco_mb),
      fn(state, msg) { tratar(state, msg, name, intervalo_ms) },
      name,
    )
  {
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
  supervisionado_com_disco(name, fn() { 0 })
}

pub fn supervisionado_com_disco(
  name: process.Name(MensagemMetrica),
  medir_disco_mb: fn() -> Int,
) -> supervision.ChildSpecification(Metricas) {
  supervision.worker(fn() {
    iniciar_actor_completo(
      Some(name),
      intervalo_amostragem_padrao_ms,
      medir_disco_mb,
    )
  })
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
        EstadoAtor(
          ..estado,
          contadores: metricas_resumo.incrementar(estado.contadores, tipo),
        ),
      )
    Consultar(resposta) -> {
      process.send(resposta, estado.contadores)
      actor.continue(estado)
    }
    ConsultarResumo(resposta) -> {
      // Inclui a leitura atual: o painel não fica zerado até o primeiro tick.
      let amostras =
        list.take(
          [amostra_atual(estado.medir_disco_mb), ..estado.amostras],
          max_amostras,
        )
      process.send(resposta, metricas_resumo.calcular_resumo(amostras))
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
            [amostra_atual(estado.medir_disco_mb), ..estado.amostras],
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

pub fn registrar(metricas: Metricas, tipo: TipoContador) -> Nil {
  let _ = ator_vivo.enviar(metricas, Incrementar(tipo))
  Nil
}

pub fn consultar(metricas: Metricas) -> Estado {
  ator_vivo.chamar(metricas, 5000, Consultar)
  |> result.unwrap(metricas_resumo.estado_inicial())
}

pub fn consultar_resumo(metricas: Metricas) -> Resumo {
  ator_vivo.chamar(metricas, 5000, ConsultarResumo)
  |> result.unwrap(metricas_resumo.calcular_resumo([]))
}

pub fn calcular_resumo(amostras: List(Amostra)) -> Resumo {
  metricas_resumo.calcular_resumo(amostras)
}

pub fn formatar(estado: Estado) -> String {
  metricas_resumo.formatar(
    estado,
    memoria_total_mb(),
    memoria_processos_mb(),
    contagem_processos(),
  )
}

pub fn memoria_total_mb() -> Int {
  sistema.memoria_total_mb()
}

pub fn memoria_processos_mb() -> Int {
  sistema.memoria_processos_mb()
}

pub fn contagem_processos() -> Int {
  sistema.contagem_processos()
}

fn amostra_atual(medir_disco_mb: fn() -> Int) -> Amostra {
  metricas_resumo.Amostra(
    mem_mb: memoria_total_mb(),
    disco_mb: medir_disco_mb(),
  )
}
