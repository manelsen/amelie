// Actor de manutenção periódica como OTP Actor supervisionado.
// Executa tarefas de limpeza de arquivos órfãos, contextos de vídeo expirados
// e manutenção do banco de dados.

import dominio/erro.{type Erro}
import dominio/video_contexto
import gleam/erlang/process.{type Subject}
import gleam/erlang/reference.{type Reference}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import logging
import portas/transacao_porta.{type TransacaoPorta}
import portas/video_contexto_porta.{type VideoContextoPorta, VideoContextoPorta}
import shell/arquivos_temporarios
import shell/ator_vivo
import shell/sistema

// 1 hora em ms
pub const intervalo_padrao_ms = 3_600_000

// Idade máxima para mídias temporárias em segundos (1 hora)
const max_idade_midia_segundos = 3600

pub type DependenciasManutencao {
  DependenciasManutencao(
    transacoes: TransacaoPorta,
    video_contexto: VideoContextoPorta,
    deletar_arquivo_remoto: fn(String) -> Result(Nil, Erro),
  )
}

pub type MensagemManutencao {
  /// Disparo periódico. `marca` identifica o timer: o ator só aceita o Tick
  /// cuja marca é a do timer que ele mesmo agendou por último. `send_after`
  /// para um nome resolve o destino só na entrega, então um timer agendado
  /// antes de um restart chega ao ator novo; sem a marca, ele somaria uma
  /// segunda cadeia de manutenção à cadeia do Tick inicial, para sempre.
  Tick(marca: Reference)
  ExecutarManutencao(resposta: Subject(Nil))
}

pub type EstadoManutencao {
  EstadoManutencao(
    deps: DependenciasManutencao,
    intervalo_ms: Int,
    destino_tick: Subject(MensagemManutencao),
    tick_esperado: Reference,
  )
}

fn deps_apenas_transacoes(
  transacoes: TransacaoPorta,
) -> DependenciasManutencao {
  DependenciasManutencao(
    transacoes: transacoes,
    video_contexto: VideoContextoPorta(
      obter: fn(_) { Ok(None) },
      salvar: fn(_) { Ok(Nil) },
      decrementar_perguntas: fn(_) { Ok(0) },
      remover: fn(_) { Ok(None) },
      limpar_expirados: fn(_) { Ok([]) },
    ),
    deletar_arquivo_remoto: fn(_) { Ok(Nil) },
  )
}

pub fn iniciar_actor(
  transacoes: TransacaoPorta,
  intervalo_ms: Int,
  name: Option(process.Name(MensagemManutencao)),
) -> Result(actor.Started(Subject(MensagemManutencao)), actor.StartError) {
  iniciar_actor_completo(deps_apenas_transacoes(transacoes), intervalo_ms, name)
}

pub fn iniciar_actor_completo(
  deps: DependenciasManutencao,
  intervalo_ms: Int,
  name: Option(process.Name(MensagemManutencao)),
) -> Result(actor.Started(Subject(MensagemManutencao)), actor.StartError) {
  let marca = reference.new()
  let builder =
    actor.new_with_initialiser(1000, fn(eu) {
      let destino = case name {
        Some(n) -> process.named_subject(n)
        None -> eu
      }
      process.send_after(destino, 10_000, Tick(marca))
      EstadoManutencao(
        deps: deps,
        intervalo_ms: intervalo_ms,
        destino_tick: destino,
        tick_esperado: marca,
      )
      |> actor.initialised
      |> actor.returning(destino)
      |> Ok
    })
    |> actor.on_message(tratar)

  let builder = case name {
    Some(n) -> actor.named(builder, n)
    None -> builder
  }

  actor.start(builder)
}

pub fn supervisionado(
  transacoes: TransacaoPorta,
  intervalo_ms: Int,
  name: process.Name(MensagemManutencao),
) -> supervision.ChildSpecification(Subject(MensagemManutencao)) {
  supervisionado_completo(
    deps_apenas_transacoes(transacoes),
    intervalo_ms,
    name,
  )
}

pub fn supervisionado_completo(
  deps: DependenciasManutencao,
  intervalo_ms: Int,
  name: process.Name(MensagemManutencao),
) -> supervision.ChildSpecification(Subject(MensagemManutencao)) {
  supervision.worker(fn() {
    iniciar_actor_completo(deps, intervalo_ms, Some(name))
  })
}

fn tratar(
  estado: EstadoManutencao,
  msg: MensagemManutencao,
) -> actor.Next(EstadoManutencao, MensagemManutencao) {
  case msg {
    Tick(marca) if marca == estado.tick_esperado -> {
      executar_completo(estado.deps)
      let proxima = reference.new()
      process.send_after(
        estado.destino_tick,
        estado.intervalo_ms,
        Tick(proxima),
      )
      actor.continue(EstadoManutencao(..estado, tick_esperado: proxima))
    }
    // Timer de uma encarnação anterior do ator: ignora, sem reagendar.
    Tick(_) -> {
      logging.log(logging.Debug, "Manutenção: Tick obsoleto ignorado")
      actor.continue(estado)
    }
    ExecutarManutencao(resposta) -> {
      executar_completo(estado.deps)
      process.send(resposta, Nil)
      actor.continue(estado)
    }
  }
}

/// Dispara execução imediata de manutenção via ator.
pub fn executar_agora(manutencao: Subject(MensagemManutencao)) -> Nil {
  let _ = ator_vivo.chamar(manutencao, 10_000, ExecutarManutencao)
  Nil
}

/// Agenda execução periódica das rotinas de manutenção.
pub fn agendar(transacoes: TransacaoPorta, intervalo_ms: Int) -> Nil {
  let _ = iniciar_actor(transacoes, intervalo_ms, None)
  Nil
}

pub fn agendar_padrao(transacoes: TransacaoPorta) -> Nil {
  agendar(transacoes, intervalo_padrao_ms)
}

/// Executa ciclo de manutenção apenas de mídias temporárias e transações.
pub fn executar(transacoes: TransacaoPorta) -> Nil {
  executar_completo(deps_apenas_transacoes(transacoes))
}

/// Executa ciclo completo de manutenção: mídias órfãs, contextos de vídeo
/// expirados (incluindo deleção remota no provedor) e limpeza de banco.
pub fn executar_completo(deps: DependenciasManutencao) -> Nil {
  logging.log(logging.Info, "Manutenção: varrendo mídias temporárias órfãs")
  case arquivos_temporarios.limpar_antigos(max_idade_midia_segundos) {
    Ok(qtd) ->
      logging.log(
        logging.Info,
        "Manutenção: limpeza de mídias concluída ("
          <> int.to_string(qtd)
          <> " arquivos removidos)",
      )
    Error(e) ->
      logging.log(
        logging.Warning,
        "Manutenção: falha na limpeza de mídias temporárias: " <> e,
      )
  }

  let corte = sistema.agora_s() - video_contexto.validade_segundos
  case deps.video_contexto.limpar_expirados(corte) {
    Ok(uris) -> {
      list.each(uris, fn(uri) {
        deps.deletar_arquivo_remoto(uri)
        |> sistema.registrar_falha(
          "Manutenção: falha ao apagar vídeo expirado no provedor",
        )
      })
      logging.log(
        logging.Info,
        "Manutenção: limpeza de contextos de vídeo concluída ("
          <> int.to_string(list.length(uris))
          <> " removidos)",
      )
    }
    Error(e) ->
      logging.log(
        logging.Warning,
        "Manutenção: falha ao limpar contextos de vídeo expirados: "
          <> erro.descricao(e),
      )
  }

  logging.log(
    logging.Info,
    "Manutenção: limpando transações antigas e otimizando banco",
  )
  case deps.transacoes.limpar_antigas() {
    Ok(_) ->
      logging.log(
        logging.Info,
        "Manutenção: limpeza de transações e otimização do banco concluída",
      )
    Error(e) ->
      logging.log(
        logging.Warning,
        "Manutenção: falha na limpeza de transações: " <> erro.descricao(e),
      )
  }
}
