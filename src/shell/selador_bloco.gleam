//// Selagem assíncrona de blocos imutáveis de histórico via `tarefa_isolada`.

import core/privacidade
import core/prompt/montador
import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import gleam/bool
import gleam/int
import gleam/list
import gleam/result
import logging
import portas/historico_porta.{type HistoricoPorta}
import shell/sistema
import shell/tarefa_isolada

/// Timeout da selagem assíncrona em background (3 min). Mantido acima de
/// `cliente_http.timeout_ia_ms` (120s) para comportar latência do Gemini Flex
/// e eventual fallback para Standard.
pub const timeout_selagem_ms = 180_000

/// Dispara em segundo plano a verificação e selagem de um bloco imutável caso
/// os turnos abertos tenham atingido o limiar (`>= 10` turnos ou `>= 12.000`
/// chars). Erros e panics são isolados e nunca interrompem a resposta ao usuário.
pub fn selar_se_necessario(
  chat_id: IdChat,
  historico: HistoricoPorta,
  gerar_resumo: fn(String) -> Result(String, Erro),
) -> Nil {
  let chave = "selar:" <> id_chat.para_texto(chat_id)
  sistema.disparar(fn() {
    case sistema.adquirir_trava(chave) {
      False -> Nil
      True -> {
        let desfecho =
          tarefa_isolada.executar(
            fn() {
              selar_agora(chat_id, historico, gerar_resumo)
              |> sistema.registrar_falha(
                "Falha ao selar bloco de histórico para "
                <> privacidade.mascarar(chat_id),
              )
            },
            timeout_selagem_ms,
          )
        sistema.liberar_trava(chave)
        case desfecho {
          tarefa_isolada.Terminou -> Nil
          tarefa_isolada.Estourou ->
            logging.log(
              logging.Warning,
              "SeladorBloco: timeout após "
                <> int.to_string(timeout_selagem_ms / 1000)
                <> "s para "
                <> privacidade.mascarar(chat_id),
            )
          tarefa_isolada.Quebrou ->
            logging.log(
              logging.Warning,
              "SeladorBloco: tarefa quebrada para "
                <> privacidade.mascarar(chat_id),
            )
        }
      }
    }
  })
}

/// Versão síncrona usada internamente por `selar_se_necessario` e por testes.
/// Retorna `Ok(True)` se um bloco foi selado, `Ok(False)` se abaixo do limiar.
pub fn selar_agora(
  chat_id: IdChat,
  historico: HistoricoPorta,
  gerar_resumo: fn(String) -> Result(String, Erro),
) -> Result(Bool, Erro) {
  use abertos <- result.try(historico.obter_turnos_abertos(chat_id))
  let turnos = list.map(abertos, fn(par) { par.1 })
  use <- bool.guard(when: !montador.deve_selar_bloco(turnos), return: Ok(False))

  let bloco = list.take(abertos, montador.limiar_turnos_bloco)
  case list.first(bloco), list.last(bloco) {
    Ok(#(primeiro_id, _)), Ok(#(ultimo_id, _)) -> {
      let prompt = montador.montar_resumo_bloco(list.map(bloco, fn(p) { p.1 }))
      use resumo <- result.try(gerar_resumo(prompt))
      use _ <- result.try(historico.salvar_bloco(
        chat_id,
        primeiro_id,
        ultimo_id,
        resumo,
      ))
      Ok(True)
    }
    _, _ -> Ok(False)
  }
}
