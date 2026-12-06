import core/decisao_entrega
import dominio/erro
import dominio/id_chat
import dominio/transacao as t
import gleam/erlang/process
import gleam/erlang/reference.{type Reference}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/set
import gleam/string
import logging
import portas/mensageiro_porta.{type MensageiroPorta}
import portas/ponte_porta.{type PontePorta}
import portas/transacao_porta.{type TransacaoPorta}
import shell/ator_vivo
import shell/entrega_auditada
import shell/sistema

pub type FilaOffline =
  process.Subject(Mensagem)

pub opaque type Mensagem {
  ProcessarPendentes
  Tick(marca: Reference)
  Sincronizar(resposta: process.Subject(Nil))
}

type Estado {
  Estado(
    transacoes: TransacaoPorta,
    mensageiro: MensageiroPorta,
    ponte: PontePorta,
    tentativas_max: Int,
    intervalo_ms: Option(Int),
    destino_tick: Option(process.Subject(Mensagem)),
    tick_esperado: Reference,
    ultimo_telefone: Option(String),
    atraso_envio_ms: Int,
  )
}

const atraso_envio_producao_ms = 2000

/// Quanto tempo uma resposta para o WhatsApp espera a sessão voltar
/// (reconexão ou novo pareamento) antes de ser descartada.
pub const prazo_espera_sessao_s = 86_400

/// Identifica falhas causadas pela sessão do WhatsApp indisponível. Essas
/// falhas não consomem tentativas: a transação espera a sessão voltar.
pub fn e_erro_sessao(e: erro.Erro) -> Bool {
  erro.e_sessao_indisponivel(e)
}

/// Identifica se um erro é permanente (não deve ser retentado).
pub fn e_erro_definitivo(e: erro.Erro) -> Bool {
  erro.e_entrega_definitiva(e)
}

pub fn iniciar(
  transacoes: TransacaoPorta,
  mensageiro: MensageiroPorta,
  ponte: PontePorta,
  tentativas_max: Int,
) -> Result(FilaOffline, actor.StartError) {
  iniciar_actor(transacoes, mensageiro, ponte, tentativas_max, None)
  |> result.map(fn(started) { started.data })
}

pub fn iniciar_actor(
  transacoes: TransacaoPorta,
  mensageiro: MensageiroPorta,
  ponte: PontePorta,
  tentativas_max: Int,
  name: Option(process.Name(Mensagem)),
) -> Result(actor.Started(FilaOffline), actor.StartError) {
  iniciar_actor_periodico(
    transacoes,
    mensageiro,
    ponte,
    tentativas_max,
    None,
    name,
  )
}

pub fn iniciar_actor_periodico(
  transacoes: TransacaoPorta,
  mensageiro: MensageiroPorta,
  ponte: PontePorta,
  tentativas_max: Int,
  intervalo_ms: Option(Int),
  name: Option(process.Name(Mensagem)),
) -> Result(actor.Started(FilaOffline), actor.StartError) {
  iniciar_actor_com_atraso(
    transacoes,
    mensageiro,
    ponte,
    tentativas_max,
    intervalo_ms,
    0,
    name,
  )
}

fn iniciar_actor_com_atraso(
  transacoes: TransacaoPorta,
  mensageiro: MensageiroPorta,
  ponte: PontePorta,
  tentativas_max: Int,
  intervalo_ms: Option(Int),
  atraso_envio_ms: Int,
  name: Option(process.Name(Mensagem)),
) -> Result(actor.Started(FilaOffline), actor.StartError) {
  let marca = reference.new()
  let builder =
    actor.new_with_initialiser(1000, fn(eu) {
      let destino = case name {
        Some(n) -> process.named_subject(n)
        None -> eu
      }
      case intervalo_ms {
        Some(ms) -> {
          process.send_after(destino, ms, Tick(marca))
          Nil
        }
        None -> Nil
      }
      Estado(
        transacoes: transacoes,
        mensageiro: mensageiro,
        ponte: ponte,
        tentativas_max: tentativas_max,
        intervalo_ms: intervalo_ms,
        destino_tick: Some(destino),
        tick_esperado: marca,
        ultimo_telefone: None,
        atraso_envio_ms: atraso_envio_ms,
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
  mensageiro: MensageiroPorta,
  ponte: PontePorta,
  tentativas_max: Int,
  name: process.Name(Mensagem),
) -> supervision.ChildSpecification(FilaOffline) {
  supervision.worker(fn() {
    iniciar_actor(transacoes, mensageiro, ponte, tentativas_max, Some(name))
  })
}

pub fn supervisionado_periodico(
  transacoes: TransacaoPorta,
  mensageiro: MensageiroPorta,
  ponte: PontePorta,
  tentativas_max: Int,
  intervalo_ms: Int,
  name: process.Name(Mensagem),
) -> supervision.ChildSpecification(FilaOffline) {
  supervision.worker(fn() {
    iniciar_actor_com_atraso(
      transacoes,
      mensageiro,
      ponte,
      tentativas_max,
      Some(intervalo_ms),
      atraso_envio_producao_ms,
      Some(name),
    )
  })
}

fn tratar(state: Estado, msg: Mensagem) -> actor.Next(Estado, Mensagem) {
  case msg {
    ProcessarPendentes -> {
      logging.log(logging.Debug, "FilaOffline: processando pendentes")
      let novo_estado = processar_pendentes(state)
      actor.continue(novo_estado)
    }

    Tick(marca) if marca == state.tick_esperado -> {
      logging.log(logging.Debug, "FilaOffline: processando pendentes")
      let novo_estado = processar_pendentes(state)
      let proxima = reference.new()
      case novo_estado.intervalo_ms, novo_estado.destino_tick {
        Some(ms), Some(destino) -> {
          process.send_after(destino, ms, Tick(proxima))
          Nil
        }
        _, _ -> Nil
      }
      actor.continue(Estado(..novo_estado, tick_esperado: proxima))
    }

    Tick(_) -> actor.continue(state)

    Sincronizar(resposta) -> {
      process.send(resposta, Nil)
      actor.continue(state)
    }
  }
}

/// Solicita o processamento assíncrono das transações pendentes.
pub fn disparar(fila: FilaOffline) -> Nil {
  process.send(fila, ProcessarPendentes)
}

/// Barreira síncrona: garante que todas as mensagens anteriores enviadas ao
/// ator já foram completamente processadas.
pub fn sincronizar(fila: FilaOffline) -> Nil {
  let _ = ator_vivo.chamar(fila, 2000, Sincronizar)
  Nil
}

fn processar_pendentes(state: Estado) -> Estado {
  case state.transacoes.obter_pendentes() {
    Ok([]) -> {
      logging.log(logging.Debug, "FilaOffline: nenhuma transação pendente")
      case state.ultimo_telefone {
        Some(_) -> state
        None -> {
          let #(_, tel_atual) = status_whatsapp(state)
          Estado(..state, ultimo_telefone: tel_atual)
        }
      }
    }

    Ok(pendentes) -> {
      logging.log(
        logging.Info,
        "FilaOffline: encontradas "
          <> int.to_string(list.length(pendentes))
          <> " transações pendentes",
      )
      // A ponte só é consultada se houver pendente do WhatsApp, uma vez por ciclo.
      let tem_whatsapp =
        list.any(pendentes, fn(tx) {
          id_chat.canal(tx.chat_id) == id_chat.CanalWhatsapp
        })
      let tel_anterior = case state.ultimo_telefone {
        Some(_) -> state.ultimo_telefone
        None -> sistema.obter_telefone_sessao()
      }
      let #(whatsapp_disponivel, tel_atual) = case tem_whatsapp {
        True -> status_whatsapp(state)
        False -> #(False, None)
      }
      let chip_trocou = case tel_anterior, tel_atual {
        Some(ant), Some(atual) -> !mesmo_telefone(ant, atual)
        _, _ -> False
      }
      let novo_ultimo = case tel_atual {
        Some(_) -> tel_atual
        None -> state.ultimo_telefone
      }
      let agora = sistema.agora_s()
      // Um chat que falhou neste ciclo fica para o próximo: as partes de uma
      // resposta longa não podem chegar fora de ordem.
      let _ =
        list.fold(pendentes, #(set.new(), False), fn(acc, tx) {
          let #(travados, ja_enviou_wa) = acc
          case set.contains(travados, tx.chat_id) {
            True -> acc
            False -> {
              case id_chat.canal(tx.chat_id), whatsapp_disponivel {
                // Sessão fora: nada sai deste chat, então não há ordem a
                // proteger, e o prazo de cada transação precisa ser visto.
                id_chat.CanalWhatsapp, False -> {
                  aguardar_sessao(state, tx, agora)
                  acc
                }
                id_chat.CanalWhatsapp, True -> {
                  case deve_descartar_por_chip(tx, tel_atual, chip_trocou) {
                    True -> {
                      descartar_por_troca_de_chip(state, tx)
                      acc
                    }
                    False -> {
                      case ja_enviou_wa && state.atraso_envio_ms > 0 {
                        True -> process.sleep(state.atraso_envio_ms)
                        False -> Nil
                      }
                      case reenviar_transacao(state, tx) {
                        True -> #(travados, True)
                        False -> #(set.insert(travados, tx.chat_id), True)
                      }
                    }
                  }
                }
                _, _ ->
                  case reenviar_transacao(state, tx) {
                    True -> acc
                    False -> #(set.insert(travados, tx.chat_id), ja_enviou_wa)
                  }
              }
            }
          }
        })
      Estado(..state, ultimo_telefone: novo_ultimo)
    }

    Error(e) -> {
      logging.log(
        logging.Warning,
        "FilaOffline: erro ao buscar pendentes: " <> erro.descricao(e),
      )
      state
    }
  }
}

fn status_whatsapp(state: Estado) -> #(Bool, Option(String)) {
  case state.ponte.checar_status() {
    Ok(status) -> {
      case status.conectado, status.logado, status.telefone {
        True, True, Some(tel) -> sistema.definir_telefone_sessao(tel)
        _, _, _ -> Nil
      }
      #(status.conectado && status.logado, status.telefone)
    }
    Error(_) -> #(False, None)
  }
}

/// Compara dois números de telefone ignorando máscara (+, espaços, hífens)
/// e tratando a equivalência do 9º dígito para celulares brasileiros (DDI 55).
pub fn mesmo_telefone(a: String, b: String) -> Bool {
  let na = normalizar_telefone(a)
  let nb = normalizar_telefone(b)
  na != "" && na == nb
}

fn normalizar_telefone(tel: String) -> String {
  let digitos =
    tel
    |> string.to_graphemes
    |> list.filter(fn(c) {
      case c {
        "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" -> True
        _ -> False
      }
    })
    |> string.concat
  case string.starts_with(digitos, "55") && string.length(digitos) == 12 {
    False -> digitos
    True -> {
      let ddd_str = string.slice(digitos, 2, 2)
      let primeiro_local = string.slice(digitos, 4, 1)
      let ddd_valido = case int.parse(ddd_str) {
        Ok(ddd) -> ddd >= 11 && ddd <= 99
        Error(_) -> False
      }
      let celular_br = case primeiro_local {
        "6" | "7" | "8" | "9" -> True
        _ -> False
      }
      case ddd_valido && celular_br {
        True -> "55" <> ddd_str <> "9" <> string.slice(digitos, 4, 8)
        False -> digitos
      }
    }
  }
}

fn deve_descartar_por_chip(
  tx: t.Transacao,
  tel_atual: Option(String),
  chip_trocou: Bool,
) -> Bool {
  case tel_atual {
    None -> False
    Some(atual) ->
      case tx.remetente {
        "" | "bot" | "amelie" -> chip_trocou
        remetente -> !mesmo_telefone(remetente, atual)
      }
  }
}

fn descartar_por_troca_de_chip(state: Estado, tx: t.Transacao) -> Nil {
  case tx.id {
    None -> Nil
    Some(id) -> {
      state.transacoes.atualizar_erro(
        id,
        "número do WhatsApp alterado; transação do chip anterior descartada",
        tx.tentativas,
      )
      |> sistema.registrar_falha(
        "FilaOffline: falha ao registrar descarte por troca de chip "
        <> int.to_string(id),
      )
      state.transacoes.atualizar_status(id, t.Descartada)
      |> sistema.registrar_falha(
        "FilaOffline: falha ao descartar transação de chip anterior "
        <> int.to_string(id),
      )
      logging.log(
        logging.Warning,
        "FilaOffline: transação "
          <> int.to_string(id)
          <> " descartada: número do WhatsApp alterado",
      )
    }
  }
}

/// Mantém a transação pendente enquanto a sessão está fora do ar, sem gastar
/// tentativas, e descarta só depois do prazo de espera.
fn aguardar_sessao(state: Estado, tx: t.Transacao, agora: Int) -> Nil {
  case tx.id {
    None -> Nil
    Some(id) ->
      case agora - tx.criado_em > prazo_espera_sessao_s {
        True -> {
          state.transacoes.atualizar_erro(
            id,
            "sessão do WhatsApp indisponível além do prazo de espera",
            tx.tentativas,
          )
          |> sistema.registrar_falha(
            "FilaOffline: falha ao registrar expiração da transação "
            <> int.to_string(id),
          )
          state.transacoes.atualizar_status(id, t.Descartada)
          |> sistema.registrar_falha(
            "FilaOffline: falha ao descartar transação expirada "
            <> int.to_string(id),
          )
          logging.log(
            logging.Warning,
            "FilaOffline: transação "
              <> int.to_string(id)
              <> " descartada: sessão do WhatsApp indisponível além do prazo",
          )
        }
        False ->
          logging.log(
            logging.Debug,
            "FilaOffline: transação "
              <> int.to_string(id)
              <> " aguardando a sessão do WhatsApp",
          )
      }
  }
}

/// Devolve True se a transação foi entregue agora.
fn reenviar_transacao(state: Estado, tx: t.Transacao) -> Bool {
  case tx.id {
    None -> False
    Some(id) -> {
      case tx.tentativas < state.tentativas_max {
        True -> {
          logging.log(
            logging.Info,
            "FilaOffline: retry transação "
              <> int.to_string(id)
              <> " (tentativa "
              <> int.to_string(tx.tentativas + 1)
              <> ")",
          )

          case state.mensageiro.enviar(tx.chat_id, tx.conteudo) {
            Ok(_) -> {
              state.transacoes.marcar_entregue(id)
              |> sistema.registrar_falha(
                "FilaOffline: falha ao marcar transação "
                <> int.to_string(id)
                <> " como entregue",
              )
              logging.log(
                logging.Info,
                "FilaOffline: transação "
                  <> int.to_string(id)
                  <> " enviada com sucesso",
              )
              True
            }
            Error(e) -> {
              case
                entrega_auditada.registrar_falha_envio(
                  state.transacoes,
                  id,
                  tx.tentativas,
                  e,
                  "FilaOffline",
                )
              {
                decisao_entrega.RetentarDepois(..) ->
                  logging.log(
                    logging.Warning,
                    "FilaOffline: falha ao enviar transação "
                      <> int.to_string(id)
                      <> ": "
                      <> erro.descricao(e),
                  )
                decisao_entrega.AguardarSessao(..)
                | decisao_entrega.DescartarDefinitivo(..) -> Nil
              }
              False
            }
          }
        }
        False -> {
          logging.log(
            logging.Warning,
            "FilaOffline: transação "
              <> int.to_string(id)
              <> " atingiu máximo de tentativas",
          )
          state.transacoes.atualizar_status(id, t.Descartada)
          |> sistema.registrar_falha(
            "FilaOffline: falha ao descartar transação por máximo de tentativas "
            <> int.to_string(id),
          )
          False
        }
      }
    }
  }
}
