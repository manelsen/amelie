import core/recusa_conteudo
import dominio/erro
import gleam/list
import gleeunit/should

const recusa = Error(erro.ErroConteudoRecusado("frase de recusa"))

pub fn frase_exata_e_recusa_test() {
  recusa_conteudo.verificar(recusa_conteudo.frase_recusa)
  |> should.equal(recusa)
}

pub fn frase_com_variacoes_de_forma_e_recusa_test() {
  // Delimitadores, markdown, caixa, espaços e pontuação final não salvam a
  // resposta.
  [
    "Audiodescrição da imagem\n"
      <> recusa_conteudo.frase_recusa
      <> "\nFim da audiodescrição",
    "**" <> recusa_conteudo.frase_recusa <> "**",
    "  NÃO POSSO DESCREVER ESTA MÍDIA PORQUE ELA CONTÉM NUDEZ OU CONTEÚDO SEXUAL  ",
    "Não posso descrever esta mídia porque ela\ncontém nudez ou conteúdo sexual!",
    "\"Não posso descrever esta mídia porque ela contém nudez ou conteúdo sexual.\"",
  ]
  |> list.each(fn(texto) {
    recusa_conteudo.verificar(texto) |> should.equal(recusa)
  })
}

pub fn descricao_normal_passa_intacta_test() {
  let texto =
    "Audiodescrição da imagem\nFotografia de um gato laranja dormindo.\nFim da audiodescrição"
  recusa_conteudo.verificar(texto) |> should.equal(Ok(texto))
}
