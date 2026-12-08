// Dispatcher para múltiplos provedores de IA.
// Escolhe o adaptador correto baseado no provedor e roteia chamadas.
// Toda resposta gerada passa por `recusa_conteudo.verificar`: a frase de
// recusa do prompt vira `ErroConteudoRecusado` com qualquer provedor.
// Não há troca de provedor: usa só o da configuração do chat.

import core/recusa_conteudo
import dominio/config
import dominio/erro.{type Erro}
import dominio/mensagem.{type Turno}
import dominio/provedor.{type Provedor, Gemini, OpenRouter}
import gleam/option.{type Option}
import gleam/result
import portas/ia_porta.{type IAPorta, IAPorta}

pub type DespachanteIA {
  DespachanteIA(gemini: IAPorta, openrouter: IAPorta)
}

pub type DespachanteIAPorta {
  DespachanteIAPorta(
    despachante: DespachanteIA,
    provedor: Provedor,
    modelo: String,
  )
}

pub fn como_porta(disp_porta: DespachanteIAPorta) -> IAPorta {
  IAPorta(
    gerar_texto: fn(instrucao, prompt, historico, _modelo) {
      gerar_texto(
        disp_porta.despachante,
        instrucao,
        prompt,
        historico,
        disp_porta.provedor,
        disp_porta.modelo,
      )
    },
    gerar_resumo: fn(prompt, _modelo) {
      gerar_resumo(
        disp_porta.despachante,
        prompt,
        disp_porta.provedor,
        disp_porta.modelo,
      )
    },
    processar_imagem: fn(dados, mime, prompt, _modelo) {
      processar_imagem(
        disp_porta.despachante,
        dados,
        mime,
        prompt,
        disp_porta.provedor,
        disp_porta.modelo,
      )
    },
    processar_audio: fn(dados, mime, prompt, _modelo) {
      processar_audio(
        disp_porta.despachante,
        dados,
        mime,
        prompt,
        disp_porta.provedor,
        disp_porta.modelo,
      )
    },
    processar_video: fn(uri, prompt, _modelo) {
      processar_video(
        disp_porta.despachante,
        uri,
        prompt,
        disp_porta.provedor,
        disp_porta.modelo,
      )
    },
    processar_documento: fn(dados, mime, prompt, _modelo) {
      processar_documento(
        disp_porta.despachante,
        dados,
        mime,
        prompt,
        disp_porta.provedor,
        disp_porta.modelo,
      )
    },
    fazer_upload_video: fn(caminho, mime) {
      fazer_upload_video(
        disp_porta.despachante,
        caminho,
        mime,
        disp_porta.provedor,
      )
    },
    aguardar_video_ativo: fn(uri) {
      aguardar_video_ativo(disp_porta.despachante, uri, disp_porta.provedor)
    },
    deletar_arquivo: fn(uri) {
      deletar_arquivo(disp_porta.despachante, uri, disp_porta.provedor)
    },
  )
}

/// Tipo de tarefa para o roteamento híbrido de modelos no Gemini.
pub type TipoTarefa {
  TarefaTexto
  TarefaResumo
  TarefaMidia
}

/// Roteamento híbrido: quando o chat usa o padrão Gemini (`gemini-3.5-flash-lite`),
/// direciona texto e resumos de bloco para `gemini-4-hydrogen` (low) e mantém
/// mídia em `gemini-3.5-flash-lite`. Overrides explícitos ou OpenRouter seguem intactos.
pub fn modelo_para_tarefa(
  provedor: Provedor,
  modelo_config: String,
  tarefa: TipoTarefa,
) -> String {
  case provedor, modelo_config == config.modelo_padrao, tarefa {
    Gemini, True, TarefaTexto | Gemini, True, TarefaResumo ->
      config.modelo_texto_padrao
    _, _, _ -> modelo_config
  }
}

pub fn gerar_texto(
  disp: DespachanteIA,
  instrucao_sistema: Option(String),
  prompt: String,
  historico: List(Turno),
  provedor: Provedor,
  modelo: String,
) -> Result(String, Erro) {
  let porta = escolher_porta(disp, provedor)
  let modelo_efetivo = modelo_para_tarefa(provedor, modelo, TarefaTexto)
  porta.gerar_texto(instrucao_sistema, prompt, historico, modelo_efetivo)
  |> result.try(recusa_conteudo.verificar)
}

pub fn gerar_resumo(
  disp: DespachanteIA,
  prompt: String,
  provedor: Provedor,
  modelo: String,
) -> Result(String, Erro) {
  let porta = escolher_porta(disp, provedor)
  let modelo_efetivo = modelo_para_tarefa(provedor, modelo, TarefaResumo)
  porta.gerar_resumo(prompt, modelo_efetivo)
  |> result.try(recusa_conteudo.verificar)
}

pub fn processar_imagem(
  disp: DespachanteIA,
  dados: BitArray,
  mime: String,
  prompt: String,
  provedor: Provedor,
  modelo: String,
) -> Result(String, Erro) {
  let porta = escolher_porta(disp, provedor)
  let modelo_efetivo = modelo_para_tarefa(provedor, modelo, TarefaMidia)
  porta.processar_imagem(dados, mime, prompt, modelo_efetivo)
  |> result.try(recusa_conteudo.verificar)
}

pub fn processar_audio(
  disp: DespachanteIA,
  dados: BitArray,
  mime: String,
  prompt: String,
  provedor: Provedor,
  modelo: String,
) -> Result(String, Erro) {
  let porta = escolher_porta(disp, provedor)
  let modelo_efetivo = modelo_para_tarefa(provedor, modelo, TarefaMidia)
  porta.processar_audio(dados, mime, prompt, modelo_efetivo)
  |> result.try(recusa_conteudo.verificar)
}

pub fn processar_video(
  disp: DespachanteIA,
  uri: String,
  prompt: String,
  provedor: Provedor,
  modelo: String,
) -> Result(String, Erro) {
  let porta = escolher_porta(disp, provedor)
  let modelo_efetivo = modelo_para_tarefa(provedor, modelo, TarefaMidia)
  porta.processar_video(uri, prompt, modelo_efetivo)
  |> result.try(recusa_conteudo.verificar)
}

pub fn processar_documento(
  disp: DespachanteIA,
  dados: BitArray,
  mime: String,
  prompt: String,
  provedor: Provedor,
  modelo: String,
) -> Result(String, Erro) {
  let porta = escolher_porta(disp, provedor)
  let modelo_efetivo = modelo_para_tarefa(provedor, modelo, TarefaMidia)
  porta.processar_documento(dados, mime, prompt, modelo_efetivo)
  |> result.try(recusa_conteudo.verificar)
}

pub fn fazer_upload_video(
  disp: DespachanteIA,
  caminho: String,
  mime: String,
  provedor: Provedor,
) -> Result(String, Erro) {
  let porta = escolher_porta(disp, provedor)
  porta.fazer_upload_video(caminho, mime)
}

pub fn aguardar_video_ativo(
  disp: DespachanteIA,
  uri: String,
  provedor: Provedor,
) -> Result(Nil, Erro) {
  let porta = escolher_porta(disp, provedor)
  porta.aguardar_video_ativo(uri)
}

pub fn deletar_arquivo(
  disp: DespachanteIA,
  uri: String,
  provedor: Provedor,
) -> Result(Nil, Erro) {
  let porta = escolher_porta(disp, provedor)
  porta.deletar_arquivo(uri)
}

fn escolher_porta(disp: DespachanteIA, provedor: Provedor) -> IAPorta {
  case provedor {
    Gemini -> disp.gemini
    OpenRouter -> disp.openrouter
  }
}
