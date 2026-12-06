import core/metricas_resumo
import dominio/acao
import dominio/erro
import gleam/erlang/process
import gleam/option.{None}
import gleeunit/should
import helpers/fixtures
import helpers/portas_fake
import shell/ator_vivo
import shell/cache_ia
import shell/disjuntor
import shell/fila_atrasadas
import shell/fila_midia
import shell/manutencao
import shell/metricas
import shell/sistema

pub fn nome_sem_dono_nao_gera_panic_test() {
  let sem_dono = process.named_subject(process.new_name("ator_ausente"))
  ator_vivo.enviar(sem_dono, "oi") |> should.be_false
}

pub fn subject_comum_recebe_test() {
  let subject = process.new_subject()
  ator_vivo.enviar(subject, "oi") |> should.be_true
  process.receive(subject, 100) |> should.equal(Ok("oi"))
}

pub fn nome_com_dono_recebe_pelo_nome_test() {
  // A mensagem chega no formato de um envio pelo nome: quem recebe com o
  // subject nomeado a reconhece.
  let nome = process.new_name("ator_presente")
  let assert Ok(Nil) = process.register(process.self(), nome)
  let subject = process.named_subject(nome)
  ator_vivo.enviar(subject, "oi") |> should.be_true
  process.receive(subject, 100) |> should.equal(Ok("oi"))
  let _ = process.unregister(nome)
  Nil
}

pub fn esta_vivo_reflete_registro_e_morte_do_dono_test() {
  let nome = process.new_name("ator_efemero")
  let subject = process.named_subject(nome)
  ator_vivo.esta_vivo(subject) |> should.be_false

  let pronto = process.new_subject()
  let pid =
    process.spawn_unlinked(fn() {
      let assert Ok(Nil) = process.register(process.self(), nome)
      process.send(pronto, Nil)
      process.sleep(5000)
    })
  let assert Ok(Nil) = process.receive(pronto, 1000)
  ator_vivo.esta_vivo(subject) |> should.be_true

  process.kill(pid)
  process.sleep(20)
  ator_vivo.esta_vivo(subject) |> should.be_false
}

pub fn chamar_sem_dono_responde_e_timeout_test() {
  let sem_dono = process.named_subject(process.new_name("call_ausente"))
  ator_vivo.chamar(sem_dono, 100, fn(r) { r })
  |> should.equal(Error(Nil))

  let nome = process.new_name("call_presente")
  let subject = process.named_subject(nome)
  let pronto = process.new_subject()
  let pid =
    process.spawn_unlinked(fn() {
      let assert Ok(Nil) = process.register(process.self(), nome)
      process.send(pronto, Nil)
      let assert Ok(responder) = process.receive(subject, 1000)
      process.send(responder, "pong")
      // Segunda chamada fica sem resposta para exercitar o timeout.
      let _ = process.receive(subject, 1000)
      process.sleep(5000)
    })
  let assert Ok(Nil) = process.receive(pronto, 1000)

  ator_vivo.chamar(subject, 500, fn(r) { r })
  |> should.equal(Ok("pong"))
  ator_vivo.chamar(subject, 20, fn(r) { r })
  |> should.equal(Error(Nil))

  process.kill(pid)
}

pub fn atores_nomeados_sem_dono_nao_geram_panic_test() {
  let cb = process.named_subject(process.new_name("cb_ausente"))
  disjuntor.pode_executar(cb) |> should.be_true
  disjuntor.obter_estado(cb) |> should.equal(disjuntor.Fechado(0))
  disjuntor.registrar_sucesso(cb)
  disjuntor.registrar_falha(cb)

  let cache = process.named_subject(process.new_name("cache_ausente"))
  cache_ia.guardar(cache, "chave", "valor")
  cache_ia.obter(cache, "chave") |> should.equal(None)

  let met = process.named_subject(process.new_name("metricas_ausente"))
  metricas.registrar(met, metricas_resumo.MensagensProcessadas)
  metricas.consultar(met)
  |> should.equal(metricas_resumo.Estado(0, 0, 0, 0, 0, 0, 0))
  metricas.consultar_resumo(met)
  |> should.equal(metricas_resumo.Resumo(0, 0, 0, 0, 0))

  let atrasadas = process.named_subject(process.new_name("atrasadas_ausente"))
  fila_atrasadas.enfileirar(atrasadas, fn() { Nil })

  let man = process.named_subject(process.new_name("manutencao_ausente"))
  manutencao.executar_agora(man)

  let midia_ausente = process.named_subject(process.new_name("midia_ausente"))
  let filas =
    fila_midia.FilasMidia(
      imagem: midia_ausente,
      audio: midia_ausente,
      video: midia_ausente,
      documento: midia_ausente,
      sticker: midia_ausente,
      vagas_adiadas: sistema.criar_vagas(1),
    )
  let ctx =
    fila_midia.Contexto(
      cfg: fixtures.config_padrao(),
      ia: portas_fake.ia_ok("ok"),
      mensageiro: portas_fake.mensageiro_ok(),
      transacoes: portas_fake.transacao_noop(),
      historico: portas_fake.historico_vazio(),
      video_contexto: portas_fake.video_contexto_noop(),
      metricas: met,
      ao_recusar: fila_midia.recusa_padrao,
      atrasada: False,
    )
  fila_midia.enfileirar(
    filas,
    fixtures.chat_id(),
    fixtures.mensagem_imagem(),
    acao.MidiaImagem,
    ctx,
  )
  |> should.equal(
    Error(erro.ia_servico("fila de mídia temporariamente indisponível")),
  )
}
