import core/telegram_html
import gleeunit/should

pub fn converte_negrito_e_escapa_html_test() {
  telegram_html.para_html("Olá **mundo** <script> & 1 < 2")
  |> should.equal("Olá <b>mundo</b> &lt;script&gt; &amp; 1 &lt; 2")
}

pub fn preserva_tags_telegram_e_links_test() {
  telegram_html.para_html(
    "<h2>Título</h2><p>Veja <a href=\"https://example.com?a=1&b=2\">aqui</a> e <code>x</code>.</p>",
  )
  |> should.equal(
    "<b>Título</b>\nVeja <a href=\"https://example.com?a=1&amp;b=2\">aqui</a> e <code>x</code>.\n\n",
  )
}

pub fn ignora_negrito_malformado_e_asteriscos_triplos_test() {
  telegram_html.para_html("** sem fechar ou ***triplo***")
  |> should.equal("** sem fechar ou ***triplo***")
}

pub fn mapear_emoji_substitui_nao_suportados_test() {
  telegram_html.mapear_emoji("⌛") |> should.equal("🤔")
  telegram_html.mapear_emoji("🆗") |> should.equal("👍")
  telegram_html.mapear_emoji("⚠️") |> should.equal("😢")
  telegram_html.mapear_emoji("🔥") |> should.equal("🔥")
}
