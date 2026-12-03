import core/extrator_html
import gleam/string
import gleeunit/should

pub fn extrai_article_removendo_blocos_inuteis_test() {
  let html =
    "<html><head><style>.x{color:red}</style><script>bad()</script></head>"
    <> "<body><nav>Menu</nav><main>Curto</main>"
    <> "<article><p>Artigo principal com conteúdo longo suficiente para passar do limite de cinquenta caracteres.</p></article>"
    <> "<footer>Rodapé</footer></body></html>"

  let texto = extrator_html.extrair_artigo(html)
  string.contains(texto, "Artigo principal com conteúdo longo")
  |> should.be_true
  string.contains(texto, "Menu") |> should.be_false
  string.contains(texto, "Rodapé") |> should.be_false
  string.contains(texto, "bad()") |> should.be_false
}

pub fn cai_para_main_quando_article_ausente_ou_curto_test() {
  let html =
    "<article>Oi</article><main><p>Texto do bloco main com mais de cinquenta caracteres para ser selecionado no fallback.</p></main>"
  let texto = extrator_html.extrair_texto(html)
  string.contains(texto, "Texto do bloco main") |> should.be_true
}

pub fn trunca_respeitando_max_chars_test() {
  let longo = string.repeat("a", extrator_html.max_chars + 100)
  let truncado = extrator_html.extrair_artigo("<p>" <> longo <> "</p>")
  string.length(truncado) |> should.equal(extrator_html.max_chars + 1)
  string.ends_with(truncado, "…") |> should.be_true
}
