// Busca e extrai texto de URLs para injeção no contexto da IA.

import core/extrator_html
import dominio/erro.{type Erro}
import gleam/result
import portas/ponte_porta.{type PontePorta}

pub const max_chars = extrator_html.max_chars

pub fn buscar(ponte: PontePorta, url: String) -> Result(String, Erro) {
  ponte.buscar_pagina(url)
  |> result.map(extrator_html.extrair_artigo)
}

pub fn extrair_texto(html: String) -> String {
  extrator_html.extrair_texto(html)
}
