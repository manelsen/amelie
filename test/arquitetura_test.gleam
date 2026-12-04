//// Guarda das camadas do hexágono. Lê os imports e diretivas `@external` de
//// `src/` e falha se algum módulo violar as regras de dependência ou FFI.

import gleam/list
import gleam/string
import simplifile

const camadas = ["dominio", "portas", "core", "adaptadores", "shell"]

/// Único módulo fora das camadas: monta adaptadores e portas.
const ponto_de_entrada = "amelie"

const arquivos_external_permitidos = [
  "src/adaptadores/gemini_upload.gleam",
  "src/adaptadores/whatsmeow_webhook.gleam",
  "src/shell/arquivos_temporarios.gleam",
  "src/shell/ator_vivo.gleam",
  "src/shell/sistema.gleam",
  "src/shell/tarefa_isolada.gleam",
]

fn camadas_permitidas(camada: String) -> List(String) {
  case camada {
    "dominio" -> ["dominio"]
    "portas" -> ["dominio"]
    "core" -> ["core", "dominio"]
    "adaptadores" -> ["adaptadores", "core", "dominio", "portas"]
    "shell" -> ["shell", "core", "dominio", "portas"]
    // Módulo solto fora das camadas: não pode depender de nenhuma.
    _ -> []
  }
}

fn camada_de(modulo: String) -> String {
  case string.split_once(modulo, "/") {
    Ok(#(primeira, _)) -> primeira
    Error(_) -> modulo
  }
}

fn bibliotecas_bloqueadas(camada: String, e_entrada: Bool) -> List(String) {
  case e_entrada, camada {
    True, _ -> []
    False, "dominio" | False, "portas" | False, "core" -> [
      "sqlight", "mist", "gleam/httpc", "simplifile", "dot_env", "logging",
      "gleam/erlang", "gleam/otp",
    ]
    False, "shell" -> [
      "sqlight", "mist", "gleam/httpc", "simplifile", "dot_env",
    ]
    False, "adaptadores" -> ["dot_env"]
    False, _ -> ["sqlight", "mist", "gleam/httpc", "simplifile", "dot_env"]
  }
}

fn e_biblioteca_bloqueada(importado: String, bloqueadas: List(String)) -> Bool {
  list.any(bloqueadas, fn(lib) {
    importado == lib || string.starts_with(importado, lib <> "/")
  })
}

/// Linhas `import` e ocorrência de `@external(` fora de strings e comentários.
fn escanear_codigo(fonte: String) -> #(List(String), Bool) {
  let #(achados, tem_external, _) =
    string.split(fonte, "\n")
    |> list.fold(#([], False, False), fn(estado, linha) {
      let #(achados, tem_ext, em_string) = estado
      let aparada = string.trim_start(linha)
      let comentada = !em_string && string.starts_with(aparada, "//")
      let achados = case !em_string && !comentada, aparada {
        True, "import " <> resto -> [modulo_importado(resto), ..achados]
        _, _ -> achados
      }
      let tem_ext =
        tem_ext
        || {
          !em_string && !comentada && string.starts_with(aparada, "@external(")
        }
      #(
        achados,
        tem_ext,
        termina_em_string(string.to_graphemes(linha), em_string),
      )
    })
  #(list.reverse(achados), tem_external)
}

fn modulo_importado(resto: String) -> String {
  let resto = string.trim_start(resto)
  case string.split_once(resto, " ") {
    Ok(#(modulo, _)) -> trim_import(modulo)
    Error(_) -> trim_import(resto)
  }
}

/// Diz se a linha termina dentro de uma string, dado se começou dentro de uma.
/// Fora de string, `//` encerra a linha; dentro, `\` escapa o próximo caractere.
fn termina_em_string(caracteres: List(String), em_string: Bool) -> Bool {
  case em_string, caracteres {
    _, [] -> em_string
    False, ["/", "/", ..] -> False
    False, ["\"", ..resto] -> termina_em_string(resto, True)
    False, [_, ..resto] -> termina_em_string(resto, False)
    True, ["\\", _, ..resto] -> termina_em_string(resto, True)
    True, ["\"", ..resto] -> termina_em_string(resto, False)
    True, [_, ..resto] -> termina_em_string(resto, True)
  }
}

// `import a/b.{type X}` → `a/b`
fn trim_import(modulo: String) -> String {
  case string.split_once(modulo, ".") {
    Ok(#(nome, _)) -> nome
    Error(_) -> string.trim(modulo)
  }
}

/// Lista "arquivo: import proibido" ou "arquivo: @external" para cada violação.
pub fn violacoes(arquivo: String, fonte: String) -> List(String) {
  let modulo =
    arquivo
    |> string.replace("src/", "")
    |> string.replace(".gleam", "")
  let camada = camada_de(modulo)
  let e_entrada = modulo == ponto_de_entrada
  let permitidas = case e_entrada {
    True -> camadas
    False -> camadas_permitidas(camada)
  }
  let bloqueadas = bibliotecas_bloqueadas(camada, e_entrada)
  let #(lista_imports, tem_external) = escanear_codigo(fonte)

  let violacoes_imports =
    lista_imports
    |> list.filter(fn(importado) {
      let alvo = camada_de(importado)
      case importado == ponto_de_entrada || list.contains(camadas, alvo) {
        True -> !list.contains(permitidas, alvo)
        False -> e_biblioteca_bloqueada(importado, bloqueadas)
      }
    })
    |> list.map(fn(importado) { arquivo <> ": " <> importado })

  case tem_external && !list.contains(arquivos_external_permitidos, arquivo) {
    True -> list.append(violacoes_imports, [arquivo <> ": @external"])
    False -> violacoes_imports
  }
}

pub fn camadas_respeitadas_test() {
  let assert Ok(arquivos) = simplifile.get_files(in: "src")
  let achados =
    arquivos
    |> list.filter(string.ends_with(_, ".gleam"))
    |> list.flat_map(fn(arquivo) {
      let assert Ok(fonte) = simplifile.read(arquivo)
      violacoes(arquivo, fonte)
    })
  assert achados == []
}

pub fn guarda_acusa_shell_importando_adaptador_test() {
  assert violacoes("src/shell/x.gleam", "import adaptadores/telegram_http\n")
    == ["src/shell/x.gleam: adaptadores/telegram_http"]
}

pub fn guarda_acusa_core_importando_porta_test() {
  assert violacoes(
      "src/core/x.gleam",
      "import dominio/acao\nimport portas/ia_porta.{type IAPorta}\n",
    )
    == ["src/core/x.gleam: portas/ia_porta"]
}

pub fn guarda_acusa_infraestrutura_fora_dos_adaptadores_test() {
  assert violacoes("src/shell/x.gleam", "import sqlight\nimport gleam/list\n")
    == ["src/shell/x.gleam: sqlight"]
  assert violacoes("src/adaptadores/x.gleam", "import sqlight\n") == []
  assert violacoes("src/amelie.gleam", "import adaptadores/x\n") == []
}

pub fn guarda_so_libera_o_ponto_de_entrada_real_test() {
  assert violacoes(
      "src/utilitarios.gleam",
      "import sqlight\nimport adaptadores/x\nimport gleam/list\n",
    )
    == [
      "src/utilitarios.gleam: sqlight",
      "src/utilitarios.gleam: adaptadores/x",
    ]
}

pub fn guarda_acusa_porta_importando_porta_test() {
  assert violacoes("src/portas/x.gleam", "import portas/y\nimport dominio/z\n")
    == ["src/portas/x.gleam: portas/y"]
}

pub fn guarda_acusa_camada_importando_o_ponto_de_entrada_test() {
  assert violacoes("src/core/x.gleam", "import amelie\n")
    == ["src/core/x.gleam: amelie"]
}

pub fn guarda_ignora_import_dentro_de_string_test() {
  let fonte =
    "import dominio/a\npub const exemplo = \"\nimport sqlight\n\\\" ainda\n\"\n// \"\nimport sqlight\n"
  assert violacoes("src/dominio/x.gleam", fonte)
    == ["src/dominio/x.gleam: sqlight"]
}

pub fn guarda_acusa_import_recuado_test() {
  assert violacoes("src/shell/x.gleam", "  import adaptadores/telegram_http\n")
    == ["src/shell/x.gleam: adaptadores/telegram_http"]
}

pub fn guarda_acusa_import_com_espacos_extras_test() {
  assert violacoes("src/shell/x.gleam", "import  adaptadores/telegram_http\n")
    == ["src/shell/x.gleam: adaptadores/telegram_http"]
}

pub fn guarda_nao_estende_a_excecao_a_submodulos_da_entrada_test() {
  assert violacoes("src/amelie/utilitarios.gleam", "import adaptadores/x\n")
    == ["src/amelie/utilitarios.gleam: adaptadores/x"]
}

pub fn guarda_bloqueia_efeitos_e_external_em_camadas_puras_test() {
  let fonte =
    "import simplifile\nimport dot_env\nimport logging\nimport gleam/erlang/process\nimport gleam/otp/actor\n@external(erlang, \"x\", \"y\")\nfn foo() -> Nil\n"
  assert violacoes("src/core/x.gleam", fonte)
    == [
      "src/core/x.gleam: simplifile",
      "src/core/x.gleam: dot_env",
      "src/core/x.gleam: logging",
      "src/core/x.gleam: gleam/erlang/process",
      "src/core/x.gleam: gleam/otp/actor",
      "src/core/x.gleam: @external",
    ]
  assert violacoes("src/dominio/x.gleam", "import logging\n")
    == ["src/dominio/x.gleam: logging"]
}

pub fn guarda_bloqueia_simplifile_e_dot_env_no_shell_test() {
  assert violacoes("src/shell/x.gleam", "import simplifile\nimport dot_env\n")
    == ["src/shell/x.gleam: simplifile", "src/shell/x.gleam: dot_env"]
}

pub fn guarda_bloqueia_external_fora_da_fronteira_e_libera_permitidos_test() {
  let com_external = "@external(erlang, \"a\", \"b\")\nfn f() -> Nil\n"
  assert violacoes("src/shell/fila_midia.gleam", com_external)
    == ["src/shell/fila_midia.gleam: @external"]
  assert violacoes("src/adaptadores/gemini_http.gleam", com_external)
    == ["src/adaptadores/gemini_http.gleam: @external"]
  assert violacoes("src/amelie.gleam", com_external)
    == ["src/amelie.gleam: @external"]
  assert violacoes("src/shell/sistema.gleam", com_external) == []
  assert violacoes("src/adaptadores/gemini_upload.gleam", com_external) == []
}

pub fn guarda_permite_adaptador_importar_core_test() {
  assert violacoes(
      "src/adaptadores/telegram_http.gleam",
      "import core/telegram_html\n",
    )
    == []
}
