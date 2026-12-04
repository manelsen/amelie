import gleam/erlang/process
import gleam/list
import gleeunit/should
import shell/sistema

pub fn vagas_respeitam_o_teto_e_voltam_ao_liberar_test() {
  let vagas = sistema.criar_vagas(2)
  sistema.reservar_vaga(vagas) |> should.be_true
  sistema.reservar_vaga(vagas) |> should.be_true
  sistema.reservar_vaga(vagas) |> should.be_false
  sistema.liberar_vaga(vagas)
  sistema.reservar_vaga(vagas) |> should.be_true
  sistema.liberar_vaga(vagas)
  sistema.liberar_vaga(vagas)
}

pub fn tentativa_sem_vaga_nao_ocupa_vaga_test() {
  // Recusas seguidas não podem deixar o contador acima do teto.
  let vagas = sistema.criar_vagas(1)
  sistema.reservar_vaga(vagas) |> should.be_true
  sistema.reservar_vaga(vagas) |> should.be_false
  sistema.reservar_vaga(vagas) |> should.be_false
  sistema.liberar_vaga(vagas)
  sistema.reservar_vaga(vagas) |> should.be_true
  sistema.liberar_vaga(vagas)
}

pub fn primeiras_reservas_simultaneas_usam_o_mesmo_contador_test() {
  let vagas = sistema.criar_vagas(10)
  let quem_responde = process.new_subject()
  list.repeat(Nil, 50)
  |> list.each(fn(_) {
    process.spawn(fn() {
      process.send(quem_responde, sistema.reservar_vaga(vagas))
    })
  })
  let aceitas =
    list.repeat(Nil, 50)
    |> list.map(fn(_) {
      let assert Ok(aceita) = process.receive(quem_responde, 5000)
      aceita
    })
    |> list.count(fn(aceita) { aceita })
  aceitas |> should.equal(10)
  sistema.reservar_vaga(vagas) |> should.be_false
  list.repeat(Nil, 10) |> list.each(fn(_) { sistema.liberar_vaga(vagas) })
}

pub fn instancias_de_vagas_sao_isoladas_test() {
  let vagas_a = sistema.criar_vagas(1)
  let vagas_b = sistema.criar_vagas(1)
  sistema.reservar_vaga(vagas_a) |> should.be_true
  sistema.reservar_vaga(vagas_a) |> should.be_false
  sistema.reservar_vaga(vagas_b) |> should.be_true
  sistema.liberar_vaga(vagas_a)
  sistema.liberar_vaga(vagas_b)
}
