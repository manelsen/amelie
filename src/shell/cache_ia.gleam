//// Cache de respostas de IA com TTL.
//// Evita chamadas repetidas para prompts idênticos no mesmo contexto.
//// Chave: SHA256 dos argumentos completos serializados. TTL: 1h. Máximo: 500 entradas.

import dominio/mensagem.{type Turno, TurnoAssistente, TurnoUsuario}
import gleam/bit_array
import gleam/crypto
import gleam/dict.{type Dict}
import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/string
import shell/ator_vivo
import shell/sistema

// 1 hora em ms
const ttl_ms = 3_600_000

const max_entradas = 500

pub type CacheIA =
  Subject(MensagemCache)

pub opaque type MensagemCache {
  Obter(chave: String, resposta: Subject(Option(String)))
  Guardar(chave: String, valor: String)
}

type EntradaCache {
  EntradaCache(valor: String, expira_em: Int)
}

type Estado =
  Dict(String, EntradaCache)

pub fn iniciar() -> Result(CacheIA, actor.StartError) {
  iniciar_actor(None)
  |> result.map(fn(started) { started.data })
}

pub fn iniciar_actor(
  name: Option(process.Name(MensagemCache)),
) -> Result(actor.Started(CacheIA), actor.StartError) {
  ator_vivo.iniciar_ator(dict.new(), tratar, name)
}

pub fn supervisionado(
  name: process.Name(MensagemCache),
) -> supervision.ChildSpecification(CacheIA) {
  supervision.worker(fn() { iniciar_actor(Some(name)) })
}

fn tratar(
  estado: Estado,
  msg: MensagemCache,
) -> actor.Next(Estado, MensagemCache) {
  case msg {
    Obter(chave, resposta) -> {
      process.send(resposta, buscar(estado, chave))
      actor.continue(estado)
    }
    Guardar(chave, valor) -> actor.continue(inserir(estado, chave, valor))
  }
}

fn buscar(estado: Estado, chave: String) -> Option(String) {
  case dict.get(estado, chave) {
    Error(_) -> None
    Ok(entrada) ->
      case sistema.agora_ms() < entrada.expira_em {
        True -> Some(entrada.valor)
        False -> None
      }
  }
}

fn inserir(estado: Estado, chave: String, valor: String) -> Estado {
  let agora = sistema.agora_ms()
  let estado = case dict.size(estado) >= max_entradas {
    True -> {
      let estado_limpo = dict.filter(estado, fn(_k, v) { agora < v.expira_em })
      case dict.size(estado_limpo) >= max_entradas {
        True -> evict(estado_limpo)
        False -> estado_limpo
      }
    }
    False -> estado
  }
  dict.insert(
    estado,
    chave,
    EntradaCache(valor: valor, expira_em: agora + ttl_ms),
  )
}

fn evict(estado: Estado) -> Estado {
  case list.first(dict.to_list(estado)) {
    Ok(#(k, _)) -> dict.delete(estado, k)
    Error(_) -> estado
  }
}

/// Inclui o histórico completo e seus papéis com tamanho explícito por parte,
/// eliminando colisões por delimitadores.
pub fn chave(prompt: String, historico: List(Turno), modelo: String) -> String {
  let partes_historico =
    list.map(historico, fn(t) {
      let #(papel, conteudo) = case t {
        TurnoUsuario(c) -> #("u", c)
        TurnoAssistente(c) -> #("a", c)
      }
      bit_array.concat([parte_com_tamanho(papel), parte_com_tamanho(conteudo)])
    })
  let payload =
    bit_array.concat([
      <<"cache_v2":utf8>>,
      parte_com_tamanho(prompt),
      <<list.length(historico):int-big-size(32)>>,
      bit_array.concat(partes_historico),
      parte_com_tamanho(modelo),
    ])
  crypto.hash(crypto.Sha256, payload)
  |> bit_array.base16_encode
  |> string.lowercase
}

fn parte_com_tamanho(texto: String) -> BitArray {
  let bytes = <<texto:utf8>>
  <<bit_array.byte_size(bytes):int-big-size(32), bytes:bits>>
}

pub fn obter(cache: CacheIA, k: String) -> Option(String) {
  ator_vivo.chamar(cache, 1000, Obter(k, _))
  |> result.unwrap(None)
}

pub fn guardar(cache: CacheIA, k: String, valor: String) -> Nil {
  let _ = ator_vivo.enviar(cache, Guardar(k, valor))
  Nil
}
