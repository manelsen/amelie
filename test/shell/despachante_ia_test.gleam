// A frase de recusa do prompt vira recusa no despachante, para qualquer
// provedor: o OpenRouter não tem safetySettings.

import core/recusa_conteudo
import dominio/erro
import dominio/provedor.{Gemini, OpenRouter}
import gleam/list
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
    despachante_ia.gerar_texto(disp, "p", [], prov, "m")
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
