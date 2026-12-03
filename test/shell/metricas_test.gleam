import core/metricas_resumo
import dominio/acao.{MidiaAudio}
import gleam/erlang/process
import gleam/option.{None}
import gleeunit/should
import shell/metricas

pub fn registrar_sem_ator_no_nome_nao_derruba_quem_conta_test() {
  // Nome sem dono, como durante o reinício do ator: antes, panic.
  let metricas = process.named_subject(process.new_name("metricas_ausente"))
  metricas.registrar(metricas, metricas_resumo.MidiaPorTipo(MidiaAudio))
  |> should.equal(Nil)
}

pub fn registrar_com_ator_vivo_conta_test() {
  let assert Ok(iniciado) = metricas.iniciar_actor(None)
  metricas.registrar(iniciado.data, metricas_resumo.MidiaPorTipo(MidiaAudio))
  metricas.consultar(iniciado.data).audios |> should.equal(1)
}

pub fn calcular_resumo_identifica_pico_e_vale_test() {
  let resumo =
    metricas.calcular_resumo([
      metricas_resumo.Amostra(mem_mb: 30, disco_mb: 100),
      metricas_resumo.Amostra(mem_mb: 60, disco_mb: 80),
      metricas_resumo.Amostra(mem_mb: 40, disco_mb: 120),
    ])

  resumo.amostras |> should.equal(3)
  resumo.mem_pico_mb |> should.equal(60)
  resumo.mem_vale_mb |> should.equal(30)
  resumo.disco_pico_mb |> should.equal(120)
  resumo.disco_vale_mb |> should.equal(80)
}

pub fn consultar_resumo_inclui_leitura_atual_test() {
  let assert Ok(iniciado) = metricas.iniciar_actor(None)
  let resumo = metricas.consultar_resumo(iniciado.data)

  should.be_true(resumo.amostras > 0)
  should.be_true(resumo.mem_pico_mb >= resumo.mem_vale_mb)
  should.be_true(resumo.disco_pico_mb >= resumo.disco_vale_mb)
}
