import core/transcricao
import gleeunit/should

pub fn remove_timestamps_mm_ss_e_hh_mm_ss_e_colchetes_test() {
  transcricao.limpar_timestamps(
    "[00:01] Olá, tudo bem?\n\n\n\n00:05 Até logo.\n01:02:03 Fim.",
  )
  |> should.equal("Olá, tudo bem?\n\nAté logo.\nFim.")
}

pub fn preserva_horarios_e_paragrafos_duplos_sem_gerar_espacos_extras_test() {
  transcricao.limpar_timestamps("00:00  Primeiro   bloco\n\n00:15 Segundo")
  |> should.equal("Primeiro bloco\n\nSegundo")
}
