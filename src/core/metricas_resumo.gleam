//// Lógica pura de agregação, resumo e formatação de métricas.

import dominio/acao.{
  type TipoMidia, MidiaAudio, MidiaDocumento, MidiaImagem, MidiaSticker,
  MidiaVideo,
}
import gleam/int
import gleam/list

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

pub fn estado_inicial() -> Estado {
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

pub fn incrementar(state: Estado, tipo: TipoContador) -> Estado {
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

pub fn formatar(
  estado: Estado,
  mem_total_mb: Int,
  mem_proc_mb: Int,
  processos: Int,
) -> String {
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
  <> int.to_string(mem_total_mb)
  <> " MB`\n"
  <> "- Memória processos: `"
  <> int.to_string(mem_proc_mb)
  <> " MB`\n"
  <> "- Processos ativos: `"
  <> int.to_string(processos)
  <> "`"
}
