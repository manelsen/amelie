import adaptadores/gemini_http
import adaptadores/gemini_upload
import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/string
import gleeunit/should
import mist
import simplifile

pub fn normalizar_mime_seguro_rejeita_injecao_e_aceita_parametros_test() {
  gemini_upload.normalizar_mime_seguro("audio/ogg; codecs=opus")
  |> should.equal("audio/ogg")
  gemini_upload.normalizar_mime_seguro("IMAGE/PNG")
  |> should.equal("image/png")
  gemini_upload.normalizar_mime_seguro("Video/MP4")
  |> should.equal("video/mp4")
  gemini_upload.normalizar_mime_seguro("audio/ogg\r\nX-Evil: 1")
  |> should.equal("application/octet-stream")
  gemini_upload.normalizar_mime_seguro("video/mp4\"}},\"x\":{\"y\":\"")
  |> should.equal("application/octet-stream")
  gemini_upload.normalizar_mime_seguro("invalido")
  |> should.equal("application/octet-stream")
}

pub fn gerar_boundary_e_unico_e_aleatorio_test() {
  let b1 = gemini_upload.gerar_boundary()
  let b2 = gemini_upload.gerar_boundary()
  string.starts_with(b1, "amelie_") |> should.be_true
  { b1 == b2 } |> should.be_false
}

pub fn upload_multipart_integracao_com_servidor_http_test() {
  let uploads = process.new_subject()
  let eventos = process.new_subject()

  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      let assert Ok(host) = request.get_header(req, "host")
      let uri_arquivo = "http://" <> host <> "/files/arq-1"

      case req.method, req.path {
        http.Post, "/upload/v1beta/files" -> {
          let assert Ok(ct) = request.get_header(req, "content-type")
          let assert Ok(proto) =
            request.get_header(req, "x-goog-upload-protocol")
          let assert Ok(chave) = request.get_header(req, "x-goog-api-key")
          proto |> should.equal("multipart")
          chave |> should.equal("chave-upload")
          let assert Ok(lido) = mist.read_body(req, 1024 * 1024)
          process.send(uploads, #(ct, lido.body))

          let resp_json = "{\"file\":{\"uri\":\"" <> uri_arquivo <> "\"}}"
          response.new(200)
          |> response.set_header("content-type", "application/json")
          |> response.set_body(mist.Bytes(bytes_tree.from_string(resp_json)))
        }
        http.Get, "/files/arq-1" -> {
          process.send(eventos, "get")
          response.new(200)
          |> response.set_header("content-type", "application/json")
          |> response.set_body(
            mist.Bytes(bytes_tree.from_string("{\"state\":\"ACTIVE\"}")),
          )
        }
        http.Delete, "/files/arq-1" -> {
          process.send(eventos, "delete")
          response.new(200)
          |> response.set_body(mist.Bytes(bytes_tree.from_string("{}")))
        }
        http.Post, _ -> {
          process.send(eventos, "generate")
          let body =
            "{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Transcrição com acentuação — café!\"}]}}]}"
          response.new(200)
          |> response.set_header("content-type", "application/json")
          |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
        }
        _, _ ->
          response.new(404)
          |> response.set_body(mist.Bytes(bytes_tree.from_string("{}")))
      }
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start

  let assert Ok(numero) = process.receive(porta, 2000)
  let url_base = "http://127.0.0.1:" <> int.to_string(numero) <> "/"

  let ia = gemini_http.criar_com_prefixo("chave-upload", url_base)

  // 1. Upload + fluxo completo de áudio (bytes não-UTF8 preservados intactos)
  let bytes_audio = <<0, 255, 128, 42, 79, 103, 103>>
  ia.processar_audio(
    bytes_audio,
    "audio/ogg; codecs=opus",
    "transcreva",
    "gemini-3.5-flash-lite",
  )
  |> should.equal(Ok("Transcrição com acentuação — café!"))

  // 2. Upload de arquivo de vídeo real no disco
  let caminho = "/tmp/amelie_test_upload_video.mp4"
  let bytes_video = <<1, 2, 3, 255, 254, 0, 99>>
  let assert Ok(Nil) = simplifile.write_bits(caminho, bytes_video)
  let assert Ok(uri) = ia.fazer_upload_video(caminho, "video/mp4")
  let _ = simplifile.delete(caminho)
  uri |> should.equal(url_base <> "files/arq-1")

  // Boundaries são dinâmicos e cada corpo preserva metadados + binário bruto.
  let assert Ok(#(ct1, corpo1)) = process.receive(uploads, 1000)
  let assert Ok(#(ct2, corpo2)) = process.receive(uploads, 1000)
  string.starts_with(ct1, "multipart/related; boundary=amelie_")
  |> should.be_true
  string.starts_with(ct2, "multipart/related; boundary=amelie_")
  |> should.be_true
  { ct1 == ct2 } |> should.be_false

  contem_bits(corpo1, bytes_audio) |> should.be_true
  contem_bits(corpo2, bytes_video) |> should.be_true

  process.receive(eventos, 1000) |> should.equal(Ok("get"))
  process.receive(eventos, 1000) |> should.equal(Ok("generate"))
  process.receive(eventos, 1000) |> should.equal(Ok("delete"))
}

fn contem_bits(palheiro: BitArray, agulha: BitArray) -> Bool {
  let tam_agulha = bit_array.byte_size(agulha)
  let tam_palheiro = bit_array.byte_size(palheiro)
  case tam_palheiro < tam_agulha {
    True -> False
    False ->
      case bit_array.slice(palheiro, 0, tam_agulha) == Ok(agulha) {
        True -> True
        False ->
          case bit_array.slice(palheiro, 1, tam_palheiro - 1) {
            Ok(resto) -> contem_bits(resto, agulha)
            Error(Nil) -> False
          }
      }
  }
}
