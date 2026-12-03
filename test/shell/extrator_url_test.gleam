// Testes do extrator de conteúdo textual de páginas web (extrator_url).

import adaptadores/whatsmeow_http
import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http/response
import gleam/int
import gleam/string
import gleeunit/should
import mist
import shell/extrator_url

pub fn extrai_texto_simples_test() {
  let html =
    "<html><body><h1>Título da Notícia</h1><p>Parágrafo informativo.</p></body></html>"
  let texto = extrator_url.extrair_texto(html)
  texto |> should.equal("Título da Notícia\nParágrafo informativo.")
}

pub fn descarta_scripts_e_estilos_completamente_test() {
  let html =
    "<html><head><script>alert('malware'); var x = 123;</script><style>body { color: red; }</style></head>"
    <> "<body><p>Conteúdo real que deve sobrar.</p><script>console.log('tracker');</script></body></html>"

  let texto = extrator_url.extrair_texto(html)
  texto |> should.equal("Conteúdo real que deve sobrar.")
  string.contains(texto, "alert") |> should.be_false
  string.contains(texto, "color: red") |> should.be_false
  string.contains(texto, "tracker") |> should.be_false
}

pub fn descarta_menus_e_rodapes_test() {
  let html =
    "<body>"
    <> "<header><nav><a href='/home'>Início</a> <a href='/contato'>Contato</a></nav></header>"
    <> "<article><p>O projeto Amélie avançou para a segunda fase de melhorias de acessibilidade com sucesso.</p></article>"
    <> "<aside>Anúncios e links patrocinados</aside>"
    <> "<footer>Todos os direitos reservados 2026</footer>"
    <> "</body>"

  let texto = extrator_url.extrair_texto(html)
  string.contains(texto, "O projeto Amélie avançou") |> should.be_true
  string.contains(texto, "Início") |> should.be_false
  string.contains(texto, "Contato") |> should.be_false
  string.contains(texto, "patrocinados") |> should.be_false
  string.contains(texto, "direitos reservados") |> should.be_false
}

pub fn decodifica_entidades_html_test() {
  let html =
    "<p>Preço &amp; valor: R$&nbsp;50,00 &mdash; &ldquo;oferta especial&rdquo; &#39;amigo&#39;</p>"
  let texto = extrator_url.extrair_texto(html)
  texto |> should.equal("Preço & valor: R$ 50,00 — \"oferta especial\" 'amigo'")
}

pub fn buscar_extrai_artigo_via_ponte_http_test() {
  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      case req.path {
        "/fetch" -> {
          let assert Ok(lido) = mist.read_body(req, 1024 * 64)
          let assert Ok(corpo) = bit_array.to_string(lido.body)
          string.contains(corpo, "https://exemplo.org/materia")
          |> should.be_true
          let html =
            "<html><body><nav>Menu</nav><article><p>Conteúdo principal da reportagem extraído pela ponte com mais de cinquenta caracteres.</p></article></body></html>"
          response.new(200)
          |> response.set_header("content-type", "text/html")
          |> response.set_body(mist.Bytes(bytes_tree.from_string(html)))
        }
        _ ->
          response.new(404)
          |> response.set_body(mist.Bytes(bytes_tree.from_string("")))
      }
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start

  let assert Ok(numero) = process.receive(porta, 2000)
  let ponte =
    whatsmeow_http.criar_ponte(whatsmeow_http.Conexao(
      url: "http://127.0.0.1:" <> int.to_string(numero),
      token: "tok",
    ))

  let assert Ok(texto) =
    extrator_url.buscar(ponte, "https://exemplo.org/materia")
  string.contains(texto, "Conteúdo principal da reportagem")
  |> should.be_true
  string.contains(texto, "Menu") |> should.be_false
}
