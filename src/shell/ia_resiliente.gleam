// Camada de resiliência para chamadas de IA.
// Adiciona retry com backoff exponencial e circuit breaker sobre qualquer IAPorta.
// Equivalente ao executarComResiliencia do GerenciadorAI.js do legado.

import dominio/erro.{type Erro}
import gleam/erlang/process.{type Subject}
import gleam/option
import portas/ia_porta.{type IAPorta, IAPorta}
import shell/cache_ia.{type CacheIA}
import shell/disjuntor.{type Mensagem as CbMsg}

const max_tentativas = 3

const espera_base_padrao_ms = 1000

/// Envolve uma IAPorta com cache de respostas, retry com backoff e circuit breaker.
pub fn envolver(porta: IAPorta, cb: Subject(CbMsg), cache: CacheIA) -> IAPorta {
  envolver_com_espera(porta, cb, cache, espera_base_padrao_ms)
}

pub fn envolver_com_espera(
  porta: IAPorta,
  cb: Subject(CbMsg),
  cache: CacheIA,
  espera_base_ms: Int,
) -> IAPorta {
  IAPorta(
    gerar_texto: fn(instrucao, prompt, historico, modelo) {
      let chave_prompt = case instrucao {
        option.Some(sys) -> sys <> "\n\n" <> prompt
        option.None -> prompt
      }
      let k = cache_ia.chave(chave_prompt, historico, modelo)
      case cache_ia.obter(cache, k) {
        option.Some(cached) -> Ok(cached)
        option.None ->
          case
            com_novas_tentativas(
              fn() { porta.gerar_texto(instrucao, prompt, historico, modelo) },
              cb,
              espera_base_ms,
              1,
            )
          {
            Ok(r) -> {
              cache_ia.guardar(cache, k, r)
              Ok(r)
            }
            err -> err
          }
      }
    },
    gerar_resumo: fn(prompt, modelo) {
      com_novas_tentativas(
        fn() { porta.gerar_resumo(prompt, modelo) },
        cb,
        espera_base_ms,
        1,
      )
    },
    processar_imagem: fn(dados, mime, prompt, modelo) {
      com_novas_tentativas(
        fn() { porta.processar_imagem(dados, mime, prompt, modelo) },
        cb,
        espera_base_ms,
        1,
      )
    },
    processar_audio: fn(dados, mime, prompt, modelo) {
      com_novas_tentativas(
        fn() { porta.processar_audio(dados, mime, prompt, modelo) },
        cb,
        espera_base_ms,
        1,
      )
    },
    processar_video: fn(uri, prompt, modelo) {
      com_novas_tentativas(
        fn() { porta.processar_video(uri, prompt, modelo) },
        cb,
        espera_base_ms,
        1,
      )
    },
    processar_documento: fn(dados, mime, prompt, modelo) {
      com_novas_tentativas(
        fn() { porta.processar_documento(dados, mime, prompt, modelo) },
        cb,
        espera_base_ms,
        1,
      )
    },
    fazer_upload_video: fn(caminho, mime) {
      com_novas_tentativas(
        fn() { porta.fazer_upload_video(caminho, mime) },
        cb,
        espera_base_ms,
        1,
      )
    },
    aguardar_video_ativo: fn(uri) {
      com_novas_tentativas(
        fn() { porta.aguardar_video_ativo(uri) },
        cb,
        espera_base_ms,
        1,
      )
    },
    // Deleção é best-effort: sem retry nem CB.
    deletar_arquivo: fn(uri) { porta.deletar_arquivo(uri) },
  )
}

fn com_novas_tentativas(
  f: fn() -> Result(a, Erro),
  cb: Subject(CbMsg),
  espera_base_ms: Int,
  tentativa: Int,
) -> Result(a, Erro) {
  case disjuntor.pode_executar(cb) {
    False ->
      Error(erro.ia_servico("serviço de IA temporariamente indisponível"))
    True ->
      case f() {
        Ok(r) -> {
          disjuntor.registrar_sucesso(cb)
          Ok(r)
        }
        Error(e) ->
          case e_transiente(e) && tentativa < max_tentativas {
            True -> {
              process.sleep(espera_base_ms * pot2(tentativa))
              com_novas_tentativas(f, cb, espera_base_ms, tentativa + 1)
            }
            // Uma contagem por chamada lógica, não por tentativa. Erro da
            // requisição (4xx, conteúdo bloqueado, resposta fora do formato)
            // mostra que o provedor respondeu, então não abre o circuito.
            False -> {
              case e_falha_servico(e) {
                True -> disjuntor.registrar_falha(cb)
                False -> disjuntor.registrar_sucesso(cb)
              }
              Error(e)
            }
          }
      }
  }
}

fn e_transiente(e: Erro) -> Bool {
  erro.ia_permite_retentativa(e)
}

/// Falha do provedor ou do caminho até ele: é o que conta para o disjuntor.
pub fn e_falha_servico(e: Erro) -> Bool {
  erro.conta_para_disjuntor(e)
}

fn pot2(n: Int) -> Int {
  case n {
    1 -> 2
    2 -> 4
    _ -> 8
  }
}
