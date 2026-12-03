import adaptadores/gemini_http
import adaptadores/transacao_sqlite
import adaptadores/video_contexto_sqlite
import dominio/erro
import dominio/video_contexto.{VideoContexto}
import gleam/bytes_tree
import gleam/erlang/process
import gleam/erlang/reference
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import helpers/fixtures
import helpers/portas_fake
import mist
import portas/transacao_porta.{TransacaoPorta}
import shell/manutencao
import shell/sistema
import sqlight

pub fn manutencao_executar_chama_limpeza_transacoes_test() {
  let ref = process.new_subject()
  let porta_base = portas_fake.transacao_noop()
  let porta =
    TransacaoPorta(..porta_base, limpar_antigas: fn() {
      process.send(ref, "limpeza_chamada")
      Ok(Nil)
    })

  manutencao.executar(porta)

  process.receive(ref, 1000)
  |> should.equal(Ok("limpeza_chamada"))
}

pub fn manutencao_executar_com_erro_banco_nao_entra_em_panico_test() {
  let porta_base = portas_fake.transacao_noop()
  let porta =
    TransacaoPorta(..porta_base, limpar_antigas: fn() {
      Error(erro.ErroBancoDados("falha de teste"))
    })

  // Deve concluir sem lançar exceção / pânico
  manutencao.executar(porta)
  |> should.equal(Nil)
}

pub fn manutencao_actor_executar_agora_test() {
  let ref = process.new_subject()
  let porta_base = portas_fake.transacao_noop()
  let porta =
    TransacaoPorta(..porta_base, limpar_antigas: fn() {
      process.send(ref, "chamou_limpeza")
      Ok(Nil)
    })

  let name = process.new_name("teste_manutencao_actor")
  let assert Ok(started) =
    manutencao.iniciar_actor(porta, 3_600_000, Some(name))

  manutencao.executar_agora(started.data)

  process.receive(ref, 1000)
  |> should.equal(Ok("chamou_limpeza"))
}

// Um Tick de um timer anterior (agendado antes de um restart) não executa
// a manutenção nem abre outra cadeia de ticks.
pub fn manutencao_ignora_tick_obsoleto_test() {
  let ref = process.new_subject()
  let porta_base = portas_fake.transacao_noop()
  let porta =
    TransacaoPorta(..porta_base, limpar_antigas: fn() {
      process.send(ref, "chamou_limpeza")
      Ok(Nil)
    })

  let name = process.new_name("teste_manutencao_tick_obsoleto")
  let assert Ok(started) =
    manutencao.iniciar_actor(porta, 3_600_000, Some(name))

  process.send(started.data, manutencao.Tick(reference.new()))
  process.receive(ref, 100) |> should.equal(Error(Nil))

  // O ator segue vivo e atendendo.
  manutencao.executar_agora(started.data)
  process.receive(ref, 1000) |> should.equal(Ok("chamou_limpeza"))
}

pub fn manutencao_limpa_videos_expirados_no_sqlite_e_apaga_na_api_gemini_test() {
  use conn <- sqlight.with_connection("file:manutencao_videos?mode=memory")
  let tx_porta = transacao_sqlite.criar(conn)
  let vc_porta = video_contexto_sqlite.criar(conn)

  let deletados = process.new_subject()
  let porta = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      req.method |> should.equal(http.Delete)
      request.get_header(req, "x-goog-api-key")
      |> should.equal(Ok("chave-sec"))
      process.send(deletados, req.path)
      response.new(200)
      |> response.set_body(mist.Bytes(bytes_tree.from_string("{}")))
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(numero, _, _) { process.send(porta, numero) })
    |> mist.start
  let assert Ok(numero) = process.receive(porta, 2000)
  let base_gemini = "http://127.0.0.1:" <> int.to_string(numero) <> "/"

  let agora = sistema.agora_s()
  let exp1 = fixtures.id("55310001@s.whatsapp.net")
  let exp2 = fixtures.id("55310002@s.whatsapp.net")
  let rec = fixtures.id("55310003@s.whatsapp.net")

  vc_porta.salvar(VideoContexto(
    chat_id: exp1,
    uri: base_gemini <> "v1beta/files/exp1",
    perguntas_restantes: 2,
    criado_em: agora - video_contexto.validade_segundos - 10,
  ))
  |> should.be_ok
  vc_porta.salvar(VideoContexto(
    chat_id: exp2,
    uri: base_gemini <> "v1beta/files/exp2",
    perguntas_restantes: 1,
    criado_em: agora - video_contexto.validade_segundos - 100,
  ))
  |> should.be_ok
  vc_porta.salvar(VideoContexto(
    chat_id: rec,
    uri: base_gemini <> "v1beta/files/rec",
    perguntas_restantes: 2,
    criado_em: agora - 60,
  ))
  |> should.be_ok

  let gemini = gemini_http.criar_com_prefixo("chave-sec", base_gemini)
  manutencao.executar_completo(manutencao.DependenciasManutencao(
    transacoes: tx_porta,
    video_contexto: vc_porta,
    deletar_arquivo_remoto: gemini.deletar_arquivo,
  ))

  vc_porta.obter(exp1) |> should.equal(Ok(None))
  vc_porta.obter(exp2) |> should.equal(Ok(None))
  let assert Ok(Some(mantido)) = vc_porta.obter(rec)
  mantido.uri |> should.equal(base_gemini <> "v1beta/files/rec")

  let assert Ok(p1) = process.receive(deletados, 1000)
  let assert Ok(p2) = process.receive(deletados, 1000)
  let recebidos = list.sort([p1, p2], by: string.compare)
  recebidos |> should.equal(["/v1beta/files/exp1", "/v1beta/files/exp2"])
  process.receive(deletados, 50) |> should.be_error
}
