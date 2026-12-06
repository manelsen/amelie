import dominio/erro.{type Erro}
import dominio/id_chat.{type IdChat}
import dominio/mensagem.{type BlocoResumo, type Turno}

pub type HistoricoPorta {
  HistoricoPorta(
    obter: fn(IdChat) -> Result(List(Turno), Erro),
    /// Grava os turnos em ordem, numa operação só: ou entram todos, um
    /// colado ao outro, ou nenhum. Pergunta e resposta vão juntas, para que
    /// duas conversas concorrentes do mesmo chat não se entrelacem.
    adicionar: fn(IdChat, List(Turno)) -> Result(Nil, Erro),
    limpar: fn(IdChat) -> Result(Nil, Erro),
    /// Blocos imutáveis já selados para o chat, em ordem crescente de `indice_bloco`.
    obter_blocos: fn(IdChat) -> Result(List(BlocoResumo), Erro),
    /// Sela um novo bloco imutável (idempotente se `turno_fim_id` já foi selado).
    salvar_bloco: fn(IdChat, Int, Int, String) -> Result(Nil, Erro),
    /// Busca blocos antigos relevantes por FTS5 (BM25), filtrados pelo chat.
    buscar_blocos: fn(IdChat, String, Int) -> Result(List(BlocoResumo), Erro),
    /// Turnos ainda não selados em nenhum bloco, com seus IDs de linha.
    obter_turnos_abertos: fn(IdChat) -> Result(List(#(Int, Turno)), Erro),
  )
}
