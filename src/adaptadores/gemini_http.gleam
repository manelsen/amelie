// Adaptador HTTP para Google Gemini API.
// Implementa IAPorta.

import adaptadores/cliente_http
import adaptadores/gemini_diagnostico
import adaptadores/gemini_upload
import adaptadores/gemini_url
import dominio/erro.{type Erro}
import dominio/mensagem.{type Turno, TurnoAssistente, TurnoUsuario}
import gleam/bit_array
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import logging
import portas/ia_porta.{type IAPorta, IAPorta}

pub fn criar(api_key: String) -> IAPorta {
  criar_com_prefixo(api_key, gemini_url.prefixo_api)
}

pub fn criar_com_prefixo(
  api_key: String,
  prefixo_permitido: String,
) -> IAPorta {
  IAPorta(
    gerar_texto: fn(instrucao, prompt, historico, modelo) {
      gerar_texto(
        api_key,
        prefixo_permitido,
        instrucao,
        prompt,
        historico,
        modelo,
      )
    },
    gerar_resumo: fn(prompt, modelo) {
      gerar_resumo(api_key, prefixo_permitido, prompt, modelo)
    },
    processar_imagem: fn(dados, mime, prompt, modelo) {
      processar_inline(api_key, prefixo_permitido, dados, mime, prompt, modelo)
    },
    processar_audio: fn(dados, mime, prompt, modelo) {
      processar_audio(api_key, prefixo_permitido, dados, mime, prompt, modelo)
    },
    processar_video: fn(uri, prompt, modelo) {
      processar_video(api_key, prefixo_permitido, uri, prompt, modelo)
    },
    processar_documento: fn(dados, mime, prompt, modelo) {
      processar_inline(api_key, prefixo_permitido, dados, mime, prompt, modelo)
    },
    fazer_upload_video: fn(caminho, mime) {
      fazer_upload_video(api_key, prefixo_permitido, caminho, mime)
    },
    aguardar_video_ativo: fn(uri) {
      aguardar_video_ativo(api_key, prefixo_permitido, uri)
    },
    deletar_arquivo: fn(uri) {
      deletar_arquivo(api_key, prefixo_permitido, uri)
    },
  )
}

// ---------------------------------------------------------------------------
// Texto
// ---------------------------------------------------------------------------

fn gerar_texto(
  api_key: String,
  prefixo_permitido: String,
  instrucao_sistema: Option(String),
  prompt: String,
  historico: List(Turno),
  modelo: String,
) -> Result(String, Erro) {
  let body =
    corpo_texto_com_sistema(historico, instrucao_sistema, prompt, modelo)
  use resp_body <- result.try(post_gemini(
    api_key,
    prefixo_permitido,
    modelo,
    body,
  ))
  extrair_texto_resposta(resp_body)
}

/// Corpo da conversa de texto: histórico em turnos e a mensagem atual.
pub fn corpo_texto(historico: List(Turno), prompt: String) -> CorpoGemini {
  corpo_texto_para_modelo(historico, prompt, "gemini-3.5-flash-lite")
}

/// Corpo da conversa de texto calibrado pelo modelo (`gemini-3*`/`gemini-4-*`
/// usam `thinkingLevel: "low"`; `gemini-2.5-flash*` usa `thinkingBudget: 512`),
/// sem `system_instruction`.
pub fn corpo_texto_para_modelo(
  historico: List(Turno),
  prompt: String,
  modelo: String,
) -> CorpoGemini {
  corpo_texto_com_sistema(historico, None, prompt, modelo)
}

/// Corpo da conversa de texto com `system_instruction` explícito (sem split
/// heurístico sobre texto do usuário).
pub fn corpo_texto_com_sistema(
  historico: List(Turno),
  instrucao_sistema: Option(String),
  prompt: String,
  modelo: String,
) -> CorpoGemini {
  let campo_contents = #(
    "contents",
    json.preprocessed_array(historico_para_contents(historico, prompt)),
  )
  let campos = case instrucao_sistema {
    Some(sys) ->
      case string.trim(sys) {
        "" -> [campo_contents]
        _ -> [
          #(
            "system_instruction",
            json.object([
              #(
                "parts",
                json.preprocessed_array([
                  json.object([#("text", json.string(sys))]),
                ]),
              ),
            ]),
          ),
          campo_contents,
        ]
      }
    None -> [campo_contents]
  }
  montar_corpo(campos, 4096, pensamento_para_texto(modelo))
}

/// Indica se o modelo suporta o tier Flex (`serviceTier: "flex"`).
/// Restrito à família `gemini-4-*` para evitar HTTP 400 em modelos que não
/// aceitam o campo.
pub fn modelo_suporta_flex(modelo: String) -> Bool {
  string.starts_with(modelo, "gemini-4-")
}

fn gerar_resumo(
  api_key: String,
  prefixo_permitido: String,
  prompt: String,
  modelo: String,
) -> Result(String, Erro) {
  let chamar_standard = fn() {
    let body = corpo_resumo_para_modelo(prompt, modelo)
    use resp_body <- result.try(post_gemini(
      api_key,
      prefixo_permitido,
      modelo,
      body,
    ))
    extrair_texto_resposta(resp_body)
  }
  case modelo_suporta_flex(modelo) {
    False -> chamar_standard()
    True ->
      executar_resumo_com_fallback(
        fn() {
          let body = corpo_resumo_flex_para_modelo(prompt, modelo)
          use resp_body <- result.try(post_gemini(
            api_key,
            prefixo_permitido,
            modelo,
            body,
          ))
          extrair_texto_resposta(resp_body)
        },
        chamar_standard,
      )
  }
}

/// Tenta resumir no tier Flex (~50% de desconto) e faz fallback imediato para
/// Standard quando o servidor retorna erro transitório/capacidade (503, 429,
/// 5xx, transporte ou timeout). Erros definitivos (400/401/403 ou recusa de
/// conteúdo) não disparam fallback.
pub fn executar_resumo_com_fallback(
  tentar_flex: fn() -> Result(String, Erro),
  tentar_standard: fn() -> Result(String, Erro),
) -> Result(String, Erro) {
  case tentar_flex() {
    Ok(resumo) -> Ok(resumo)
    Error(e) ->
      case deve_fazer_fallback_flex(e) {
        True -> {
          logging.log(
            logging.Debug,
            "[Gemini] Resumo Flex indisponível ("
              <> erro.descricao(e)
              <> "); fazendo fallback para Standard",
          )
          tentar_standard()
        }
        False -> Error(e)
      }
  }
}

fn deve_fazer_fallback_flex(e: Erro) -> Bool {
  case e {
    erro.ErroIA(erro.IATransitoria, _)
    | erro.ErroIA(erro.IAServicoIndisponivel, _)
    | erro.ErroComunicacao(erro.ComunicacaoTransitoria, _)
    | erro.ErroTimeout(_) -> True
    _ -> False
  }
}

/// Corpo de sumarização de bloco de histórico: `maxOutputTokens: 4096`.
pub fn corpo_resumo_bloco(prompt: String) -> CorpoGemini {
  corpo_resumo_para_modelo(prompt, "gemini-3.5-flash-lite")
}

/// Corpo de sumarização de bloco no tier Flex (`serviceTier: "flex"` no topo
/// do JSON), com ~50% de desconto para tarefas assíncronas tolerantes à latência.
pub fn corpo_resumo_flex_para_modelo(
  prompt: String,
  modelo: String,
) -> CorpoGemini {
  montar_corpo(
    [
      #("serviceTier", json.string("flex")),
      #("contents", json.preprocessed_array([conteudo_json("user", prompt)])),
    ],
    4096,
    pensamento_para_texto(modelo),
  )
}

/// Corpo de sumarização de bloco calibrado pelo modelo (`gemini-3*`/`gemini-4-*`
/// usam `thinkingLevel: "low"`; `gemini-2.5-flash*` usa `thinkingBudget: 512`).
/// `maxOutputTokens: 4096` dá folga para thinking + resumo de ~400 tokens em blocos densos.
pub fn corpo_resumo_para_modelo(prompt: String, modelo: String) -> CorpoGemini {
  montar_corpo(
    [#("contents", json.preprocessed_array([conteudo_json("user", prompt)]))],
    4096,
    pensamento_para_texto(modelo),
  )
}

fn historico_para_contents(
  historico: List(Turno),
  prompt_atual: String,
) -> List(json.Json) {
  let turnos_json =
    list.map(historico, fn(turno) {
      case turno {
        TurnoUsuario(c) -> conteudo_json("user", c)
        TurnoAssistente(c) -> conteudo_json("model", c)
      }
    })
  list.append(turnos_json, [conteudo_json("user", prompt_atual)])
}

fn conteudo_json(role: String, text: String) -> json.Json {
  json.object([
    #("role", json.string(role)),
    #(
      "parts",
      json.preprocessed_array([json.object([#("text", json.string(text))])]),
    ),
  ])
}

// ---------------------------------------------------------------------------
// Mídia inline (imagem, áudio, documento)
// ---------------------------------------------------------------------------

fn processar_inline(
  api_key: String,
  prefixo_permitido: String,
  dados: BitArray,
  mime: String,
  prompt: String,
  modelo: String,
) -> Result(String, Erro) {
  let body = corpo_inline_para_modelo(dados, mime, prompt, modelo)
  use resp_body <- result.try(post_gemini(
    api_key,
    prefixo_permitido,
    modelo,
    body,
  ))
  extrair_texto_resposta(resp_body)
}

/// Corpo de uma mídia enviada inline (imagem, sticker, documento).
pub fn corpo_inline(
  dados: BitArray,
  mime: String,
  prompt: String,
) -> CorpoGemini {
  corpo_inline_para_modelo(dados, mime, prompt, "gemini-3.5-flash-lite")
}

/// Corpo de mídia inline calibrado pelo modelo.
pub fn corpo_inline_para_modelo(
  dados: BitArray,
  mime: String,
  prompt: String,
  modelo: String,
) -> CorpoGemini {
  // Gemini não aceita parâmetros de codec no MIME type (ex: "audio/ogg; codecs=opus").
  let mime = normalizar_mime(mime)
  let b64 = bit_array.base64_encode(dados, True)
  let parts =
    json.preprocessed_array([
      json.object([#("text", json.string(prompt))]),
      json.object([
        #(
          "inline_data",
          json.object([
            #("mime_type", json.string(mime)),
            #("data", json.string(b64)),
          ]),
        ),
      ]),
    ])
  montar_corpo(
    [
      #("contents", json.preprocessed_array([json.object([#("parts", parts)])])),
    ],
    2048,
    pensamento_para_midia(modelo),
  )
}

fn processar_audio(
  api_key: String,
  prefixo_permitido: String,
  dados: BitArray,
  mime: String,
  prompt: String,
  modelo: String,
) -> Result(String, Erro) {
  use _ <- result.try(validar_midia_nao_vazia(dados, "áudio"))

  let mime = normalizar_mime(mime)
  use uri <- result.try(
    gemini_upload.enviar_bytes(
      url_upload(prefixo_permitido),
      api_key,
      dados,
      mime,
    )
    |> interpretar_upload,
  )
  let resultado = {
    use _ <- result.try(aguardar_arquivo_ativo(
      api_key,
      prefixo_permitido,
      uri,
      "áudio",
    ))
    processar_arquivo_com_system(
      api_key,
      prefixo_permitido,
      uri,
      mime,
      prompt,
      modelo,
    )
  }
  deletar_arquivo(api_key, prefixo_permitido, uri)
  |> registrar_falha_delecao
  resultado
}

// ---------------------------------------------------------------------------
// Vídeo (via File API URI)
// ---------------------------------------------------------------------------

fn processar_video(
  api_key: String,
  prefixo_permitido: String,
  uri: String,
  prompt: String,
  modelo: String,
) -> Result(String, Erro) {
  let body = corpo_video_para_modelo(uri, prompt, modelo)
  use resp_body <- result.try(post_gemini(
    api_key,
    prefixo_permitido,
    modelo,
    body,
  ))
  extrair_texto_resposta(resp_body)
}

/// Corpo de um vídeo já enviado à File API, com o prompt junto.
pub fn corpo_video(uri: String, prompt: String) -> CorpoGemini {
  corpo_video_para_modelo(uri, prompt, "gemini-3.5-flash-lite")
}

/// Corpo de vídeo calibrado pelo modelo.
pub fn corpo_video_para_modelo(
  uri: String,
  prompt: String,
  modelo: String,
) -> CorpoGemini {
  let parts =
    json.preprocessed_array([
      json.object([#("text", json.string(prompt))]),
      json.object([
        #("file_data", json.object([#("file_uri", json.string(uri))])),
      ]),
    ])
  montar_corpo(
    [
      #("contents", json.preprocessed_array([json.object([#("parts", parts)])])),
    ],
    4096,
    pensamento_para_midia(modelo),
  )
}

/// Corpo de um arquivo da File API (áudio) com o prompt como
/// `system_instruction`.
pub fn corpo_arquivo_com_system(
  uri: String,
  mime: String,
  prompt: String,
) -> CorpoGemini {
  corpo_arquivo_com_system_para_modelo(
    uri,
    mime,
    prompt,
    "gemini-3.5-flash-lite",
  )
}

/// Corpo de arquivo da File API com `system_instruction` calibrado pelo modelo.
pub fn corpo_arquivo_com_system_para_modelo(
  uri: String,
  mime: String,
  prompt: String,
  modelo: String,
) -> CorpoGemini {
  montar_corpo(
    [
      #(
        "system_instruction",
        json.object([
          #(
            "parts",
            json.preprocessed_array([
              json.object([#("text", json.string(prompt))]),
            ]),
          ),
        ]),
      ),
      #(
        "contents",
        json.preprocessed_array([
          json.object([
            #(
              "parts",
              json.preprocessed_array([
                json.object([
                  #(
                    "file_data",
                    json.object([
                      #("mime_type", json.string(mime)),
                      #("file_uri", json.string(uri)),
                    ]),
                  ),
                ]),
              ]),
            ),
          ]),
        ]),
      ),
    ],
    8192,
    pensamento_para_midia(modelo),
  )
}

/// Limites de segurança por categoria enviados em toda chamada.
/// Mantém SEXUALLY_EXPLICIT e DANGEROUS_CONTENT em BLOCK_MEDIUM_AND_ABOVE e
/// calibra HARASSMENT/HATE_SPEECH em BLOCK_ONLY_HIGH para evitar falsos
/// positivos em transcrições de áudios encaminhados de terceiros no histórico.
pub const limites_seguranca = [
  #("HARM_CATEGORY_SEXUALLY_EXPLICIT", "BLOCK_MEDIUM_AND_ABOVE"),
  #("HARM_CATEGORY_HARASSMENT", "BLOCK_ONLY_HIGH"),
  #("HARM_CATEGORY_HATE_SPEECH", "BLOCK_ONLY_HIGH"),
  #("HARM_CATEGORY_DANGEROUS_CONTENT", "BLOCK_MEDIUM_AND_ABOVE"),
]

fn configuracoes_seguranca() -> json.Json {
  json.array(limites_seguranca, fn(par) {
    let #(categoria, limite) = par
    json.object([
      #("category", json.string(categoria)),
      #("threshold", json.string(limite)),
    ])
  })
}

/// Corpo de uma chamada `generateContent`. Opaco: só `montar_corpo` o
/// constrói, e `post_gemini` só aceita este tipo, então nenhuma requisição
/// sai sem `safetySettings`.
pub opaque type CorpoGemini {
  CorpoGemini(json: String)
}

pub fn corpo_para_texto(corpo: CorpoGemini) -> String {
  corpo.json
}

/// Configuração de raciocínio enviada em `generationConfig.thinkingConfig`.
pub type ConfigPensamento {
  SemPensamento
  Orcamento(Int)
  Nivel(String)
}

fn pensamento_para_texto(modelo: String) -> Option(ConfigPensamento) {
  case
    string.starts_with(modelo, "gemini-4-")
    || string.starts_with(modelo, "gemini-3"),
    string.starts_with(modelo, "gemini-2.5-flash")
  {
    True, _ -> Some(Nivel("low"))
    _, True -> Some(Orcamento(512))
    False, False -> None
  }
}

fn pensamento_para_midia(modelo: String) -> Option(ConfigPensamento) {
  case
    string.starts_with(modelo, "gemini-4-"),
    string.starts_with(modelo, "gemini-3"),
    string.starts_with(modelo, "gemini-2.5-flash")
  {
    True, _, _ -> Some(Nivel("low"))
    _, True, _ -> Some(Nivel("minimal"))
    _, _, True -> Some(SemPensamento)
    False, False, False -> None
  }
}

fn configuracao_geracao(
  max_output_tokens: Int,
  pensamento: Option(ConfigPensamento),
) -> json.Json {
  let campos_base = [#("maxOutputTokens", json.int(max_output_tokens))]
  let campos = case pensamento {
    None -> campos_base
    Some(p) -> {
      let thinking = case p {
        SemPensamento -> json.object([#("thinkingBudget", json.int(0))])
        Orcamento(n) -> json.object([#("thinkingBudget", json.int(n))])
        Nivel(nivel) -> json.object([#("thinkingLevel", json.string(nivel))])
      }
      list.append(campos_base, [#("thinkingConfig", thinking)])
    }
  }
  json.object(campos)
}

fn montar_corpo(
  campos: List(#(String, json.Json)),
  max_output_tokens: Int,
  pensamento: Option(ConfigPensamento),
) -> CorpoGemini {
  json.object(
    list.append(campos, [
      #("safetySettings", configuracoes_seguranca()),
      #("generationConfig", configuracao_geracao(max_output_tokens, pensamento)),
    ]),
  )
  |> json.to_string
  |> CorpoGemini
}

// Envia prompt como system_instruction (prioridade alta no Gemini) em vez de contents.
fn processar_arquivo_com_system(
  api_key: String,
  prefixo_permitido: String,
  uri: String,
  mime: String,
  prompt: String,
  modelo: String,
) -> Result(String, Erro) {
  let body = corpo_arquivo_com_system_para_modelo(uri, mime, prompt, modelo)

  use resp_body <- result.try(post_gemini(
    api_key,
    prefixo_permitido,
    modelo,
    body,
  ))
  extrair_texto_resposta(resp_body)
}

// ---------------------------------------------------------------------------
// File API — upload, poll, delete
// ---------------------------------------------------------------------------

fn url_upload(prefixo_permitido: String) -> String {
  case prefixo_permitido == gemini_url.prefixo_api {
    True -> gemini_upload.url_upload_padrao
    False -> prefixo_permitido <> "upload/v1beta/files"
  }
}

fn fazer_upload_video(
  api_key: String,
  prefixo_permitido: String,
  caminho: String,
  mime: String,
) -> Result(String, Erro) {
  gemini_upload.enviar_arquivo(
    url_upload(prefixo_permitido),
    api_key,
    caminho,
    mime,
  )
  |> interpretar_upload
}

fn interpretar_upload(
  resultado: Result(String, String),
) -> Result(String, Erro) {
  use corpo <- result.try(result.map_error(resultado, classificar_erro_upload))
  extrair_uri_arquivo(corpo)
  |> result.replace_error(erro.upload_invalido("uri ausente na resposta"))
}

fn classificar_erro_upload(msg: String) -> Erro {
  case msg {
    "upload status 5" <> _ | "upload status 429" <> _ ->
      erro.upload_servico(msg)
    "upload status " <> _ -> erro.upload_invalido(msg)
    _ -> erro.upload_servico(msg)
  }
}

// Polling com até 20 tentativas (3s cada = 60s máximo).
fn aguardar_video_ativo(
  api_key: String,
  prefixo_permitido: String,
  uri: String,
) -> Result(Nil, Erro) {
  aguardar_arquivo_ativo(api_key, prefixo_permitido, uri, "vídeo")
}

pub type EstadoArquivo {
  ArquivoAtivo
  ArquivoProcessando
  ArquivoFalhou
}

pub fn interpretar_estado_arquivo(body: String) -> EstadoArquivo {
  let decoder =
    decode.one_of(decode.at(["state"], decode.string), or: [
      decode.at(["file", "state"], decode.string),
    ])
  case json.parse(body, decoder) {
    Ok("ACTIVE") -> ArquivoAtivo
    Ok("FAILED") -> ArquivoFalhou
    _ -> ArquivoProcessando
  }
}

fn aguardar_arquivo_ativo(
  api_key: String,
  prefixo_permitido: String,
  uri: String,
  tipo: String,
) -> Result(Nil, Erro) {
  aguardar_loop_com(
    fn() {
      use req <- result.try(
        requisicao_gemini(uri, api_key, prefixo_permitido)
        |> result.map_error(fn(_) { erro.comunicacao("url de status inválida") }),
      )
      use resp <- result.try(
        cliente_http.enviar(req, cliente_http.timeout_curto_ms)
        |> result.map_error(fn(_) {
          erro.upload_servico("falha ao verificar status do " <> tipo)
        }),
      )
      Ok(#(resp.status, resp.body))
    },
    process.sleep,
    20,
    tipo,
  )
}

pub fn aguardar_loop_com(
  consultar: fn() -> Result(#(Int, String), Erro),
  dormir: fn(Int) -> Nil,
  restantes: Int,
  tipo: String,
) -> Result(Nil, Erro) {
  case restantes {
    0 ->
      Error(erro.upload_servico("timeout aguardando " <> tipo <> " ficar ativo"))
    n -> {
      use #(status, body) <- result.try(consultar())
      case status {
        200 ->
          case interpretar_estado_arquivo(body) {
            ArquivoAtivo -> Ok(Nil)
            ArquivoFalhou ->
              Error(erro.ErroMidia(
                "falha ao processar " <> tipo <> " no provedor",
              ))
            ArquivoProcessando -> {
              dormir(3000)
              aguardar_loop_com(consultar, dormir, n - 1, tipo)
            }
          }
        // 5xx são transitórios — retentar
        s if s >= 500 -> {
          dormir(3000)
          aguardar_loop_com(consultar, dormir, n - 1, tipo)
        }
        outro ->
          Error(erro.upload_invalido(
            "status inesperado ao ativar "
            <> tipo
            <> ": "
            <> int.to_string(outro),
          ))
      }
    }
  }
}

fn normalizar_mime(mime: String) -> String {
  case string.split_once(mime, ";") {
    Ok(#(base, _)) -> string.trim(base)
    Error(_) -> mime
  }
}

fn validar_midia_nao_vazia(dados: BitArray, tipo: String) -> Result(Nil, Erro) {
  case bit_array.byte_size(dados) > 0 {
    True -> Ok(Nil)
    False -> Error(erro.ErroMidia(tipo <> " vazio recebido do WhatsApp"))
  }
}

fn deletar_arquivo(
  api_key: String,
  prefixo_permitido: String,
  uri: String,
) -> Result(Nil, Erro) {
  use req <- result.try(
    requisicao_gemini(uri, api_key, prefixo_permitido)
    |> result.map_error(fn(_) { erro.comunicacao("url de deleção inválida") }),
  )

  let req = req |> request.set_method(http.Delete)
  use resp <- result.try(
    cliente_http.enviar(req, cliente_http.timeout_delecao_ms)
    |> result.map_error(fn(e) {
      erro.comunicacao(
        "falha ao apagar arquivo no Gemini: " <> string.inspect(e),
      )
    }),
  )
  interpretar_delecao(resp.status)
}

/// O áudio enviado à File API é apagado logo após o uso; se não der, a
/// resposta segue mesmo assim e a falha só vai para o log.
fn registrar_falha_delecao(resultado: Result(Nil, Erro)) -> Nil {
  case resultado {
    Ok(Nil) -> Nil
    Error(e) ->
      logging.log(
        logging.Warning,
        "[Gemini] Falha ao apagar áudio temporário: " <> erro.descricao(e),
      )
  }
}

/// Resultado de um DELETE na File API pelo status HTTP. 404 conta como
/// sucesso: o arquivo já não existe (a File API apaga sozinha após 48 h, ou
/// outra limpeza chegou antes), que é o estado pedido.
pub fn interpretar_delecao(status: Int) -> Result(Nil, Erro) {
  case status {
    s if s >= 200 && s < 300 -> Ok(Nil)
    404 -> Ok(Nil)
    s if s >= 500 || s == 429 -> Error(erro.ia_status("Gemini", s))
    s ->
      Error(erro.ia_invalida(
        "Gemini recusou apagar arquivo: status " <> int.to_string(s),
      ))
  }
}

// ---------------------------------------------------------------------------
// HTTP helper
// ---------------------------------------------------------------------------

/// Monta uma requisição autenticada para a API do Gemini. A chave vai no
/// cabeçalho `x-goog-api-key`, nunca na URL, que aparece em logs e erros.
/// Recusa qualquer host fora da API: as URIs de arquivo vêm de respostas,
/// e a chave não pode seguir para outro destino.
fn url_permitida(url: String, prefixo_permitido: String) -> Bool {
  case prefixo_permitido == gemini_url.prefixo_api {
    True -> gemini_url.url_da_api(url)
    False -> string.starts_with(url, prefixo_permitido)
  }
}

fn requisicao_gemini(
  url: String,
  api_key: String,
  prefixo_permitido: String,
) -> Result(request.Request(String), Nil) {
  case url_permitida(url, prefixo_permitido) {
    False -> Error(Nil)
    True ->
      request.to(url)
      |> result.map(request.set_header(_, "x-goog-api-key", api_key))
  }
}

fn post_gemini(
  api_key: String,
  prefixo_permitido: String,
  modelo: String,
  corpo: CorpoGemini,
) -> Result(String, Erro) {
  let url =
    prefixo_permitido <> "v1beta/models/" <> modelo <> ":generateContent"
  use _ <- result.try(case url_permitida(url, prefixo_permitido) {
    True -> Ok(Nil)
    False -> Error(erro.comunicacao("url gemini inválida"))
  })

  use resp <- result.try(
    cliente_http.post_json(
      url,
      [#("x-goog-api-key", api_key)],
      corpo_para_texto(corpo),
      cliente_http.timeout_ia_ms,
    )
    |> result.map_error(fn(e) {
      case e {
        cliente_http.UrlInvalida -> erro.comunicacao("url gemini inválida")
        cliente_http.Transporte(err) ->
          erro.comunicacao("falha ao chamar Gemini: " <> string.inspect(err))
      }
    }),
  )

  case resp.status {
    200 -> {
      case gemini_diagnostico.resumir_uso(resp.body) {
        Some(resumo) ->
          logging.log(
            logging.Debug,
            "[Gemini] Uso (" <> modelo <> "): " <> resumo,
          )
        None -> Nil
      }
      Ok(resp.body)
    }
    status -> {
      logging.log(
        nivel_log_erro_http(status),
        "[Gemini] HTTP "
          <> int.to_string(status)
          <> " ("
          <> modelo
          <> "): "
          <> gemini_diagnostico.resumir_erro_http(resp.body),
      )
      Error(erro.ia_status("Gemini", status))
    }
  }
}

/// HTTP 503 é erro transitório de capacidade (com retry/fallback automático),
/// então vai em `Debug`; demais códigos HTTP seguem em `Warning`.
pub fn nivel_log_erro_http(status: Int) -> logging.LogLevel {
  case status {
    503 -> logging.Debug
    _ -> logging.Warning
  }
}

// ---------------------------------------------------------------------------
// Decodificação de respostas JSON (gleam_json 3.x — json.parse + decode)
// ---------------------------------------------------------------------------

/// Junta o texto das partes do primeiro candidato. A resposta pode vir em
/// várias partes; partes sem texto (assinatura de pensamento, por exemplo)
/// e partes de pensamento ficam de fora em vez de derrubar a resposta.
///
/// Resposta bloqueada pelo filtro de conteúdo é recusa, mesmo que tenha
/// chegado algum texto antes do corte: esse texto não vai ao usuário.
pub fn extrair_texto_resposta(json_str: String) -> Result(String, Erro) {
  case gemini_diagnostico.motivo_bloqueio(json_str) {
    Some(motivo) -> {
      logging.log(logging.Warning, "[Gemini] Conteúdo bloqueado: " <> motivo)
      Error(erro.conteudo_recusado(motivo))
    }
    None -> extrair_texto(json_str)
  }
}

fn extrair_texto(json_str: String) -> Result(String, Erro) {
  // {"candidates":[{"content":{"parts":[{"text":"..."}, ...]}}]}
  let parte = {
    use texto <- decode.optional_field("text", "", decode.string)
    use pensamento <- decode.optional_field("thought", False, decode.bool)
    decode.success(case pensamento {
      True -> ""
      False -> texto
    })
  }
  let decoder =
    decode.at(
      ["candidates"],
      decode.list(decode.at(["content", "parts"], decode.list(parte))),
    )

  let texto = case json.parse(json_str, decoder) {
    Ok([partes, ..]) -> string.concat(partes)
    _ -> ""
  }
  case string.trim(texto) {
    "" -> {
      logging.log(
        logging.Warning,
        "[Gemini] Resposta sem texto: "
          <> gemini_diagnostico.resumir_resposta_sem_texto(json_str),
      )
      Error(erro.ia_invalida("formato de resposta Gemini inesperado"))
    }
    _ -> Ok(texto)
  }
}

fn extrair_uri_arquivo(json_str: String) -> Result(String, Nil) {
  let decoder = decode.at(["file"], decode.at(["uri"], decode.string))
  json.parse(json_str, decoder)
  |> result.map_error(fn(_) { Nil })
}
