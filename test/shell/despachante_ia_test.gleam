// A frase de recusa do prompt vira recusa no despachante, para qualquer
// provedor: o OpenRouter não tem safetySettings.

import core/recusa_conteudo
import dominio/config
import dominio/erro
import dominio/provedor.{Gemini, OpenRouter}
import gleam/list
import gleam/option.{None}
import gleeunit/should
import helpers/portas_fake
import shell/despachante_ia

const recusa = Error(erro.ErroConteudoRecusado("frase de recusa"))

pub fn frase_de_recusa_vira_recusa_nos_dois_provedores_test() {
  let disp =
    portas_fake.despachante_ia_ok(
      "Audiodescrição da imagem\n" <> recusa_conteudo.frase_recusa,
    )
  list.each([Gemini, OpenRouter], fn(prov) {
    despachante_ia.processar_imagem(disp, <<>>, "image/png", "p", prov, "m")
    |> should.equal(recusa)
    despachante_ia.processar_video(disp, "uri", "p", prov, "m")
    |> should.equal(recusa)
    despachante_ia.processar_documento(
      disp,
      <<>>,
      "application/pdf",
      "p",
      prov,
      "m",
    )
    |> should.equal(recusa)
    despachante_ia.processar_audio(disp, <<>>, "audio/ogg", "p", prov, "m")
    |> should.equal(recusa)
    despachante_ia.gerar_texto(disp, None, "p", [], prov, "m")
    |> should.equal(recusa)
  })
}

pub fn frase_de_recusa_vira_recusa_pela_porta_da_fila_test() {
  let porta =
    despachante_ia.como_porta(despachante_ia.DespachanteIAPorta(
      despachante: portas_fake.despachante_ia_ok(recusa_conteudo.frase_recusa),
      provedor: OpenRouter,
      modelo: "m",
    ))
  porta.processar_imagem(<<>>, "image/webp", "p", "m") |> should.equal(recusa)
}

pub fn resposta_normal_passa_test() {
  let disp = portas_fake.despachante_ia_ok("Um gato dormindo.")
  despachante_ia.processar_imagem(disp, <<>>, "image/png", "p", Gemini, "m")
  |> should.equal(Ok("Um gato dormindo."))
}

pub fn roteamento_hibrido_escolhe_hydrogen_para_texto_e_resumo_test() {
  despachante_ia.modelo_para_tarefa(
    Gemini,
    config.modelo_padrao,
    despachante_ia.TarefaTexto,
  )
  |> should.equal("gemini-4-hydrogen")

  despachante_ia.modelo_para_tarefa(
    Gemini,
    config.modelo_padrao,
    despachante_ia.TarefaResumo,
  )
  |> should.equal("gemini-4-hydrogen")

  despachante_ia.modelo_para_tarefa(
    Gemini,
    config.modelo_padrao,
    despachante_ia.TarefaMidia,
  )
  |> should.equal("gemini-3.5-flash-lite")

  // Override explícito ou OpenRouter não são alterados.
  despachante_ia.modelo_para_tarefa(
    Gemini,
    "gemini-3.8-flash",
    despachante_ia.TarefaTexto,
  )
  |> should.equal("gemini-3.8-flash")

  despachante_ia.modelo_para_tarefa(
    OpenRouter,
    config.modelo_padrao,
    despachante_ia.TarefaTexto,
  )
  |> should.equal(config.modelo_padrao)
}
