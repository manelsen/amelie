import gleam/int

pub type CausaComunicacao {
  ComunicacaoTransitoria
  SessaoWhatsappIndisponivel
  EntregaRecusada
}

pub type CausaIA {
  IATransitoria
  IAServicoIndisponivel
  IARequisicaoInvalida
}

pub type CausaUpload {
  UploadServicoIndisponivel
  UploadRequisicaoInvalida
}

pub type Erro {
  // Comunicação
  ErroComunicacao(causa: CausaComunicacao, descricao: String)
  ErroTimeout(operacao: String)

  // IA
  ErroIA(causa: CausaIA, descricao: String)
  /// O provedor bloqueou o conteúdo, ou o modelo respondeu com a frase de
  /// recusa. Não é falha: não se retenta, não se troca de modelo nem de
  /// provedor, e o usuário recebe só a mensagem fixa de recusa. `motivo`
  /// leva só o motivo (ex.: `finishReason=SAFETY`), nunca o conteúdo.
  ErroConteudoRecusado(motivo: String)

  // Banco
  ErroBancoDados(descricao: String)

  // Domínio
  ErroValidacao(campo: String, motivo: String)
  ErroComandoDesconhecido(nome: String)
  ErroNaoAutorizado

  // Mídia
  ErroMidia(descricao: String)
  ErroUpload(causa: CausaUpload, descricao: String)
}

pub fn comunicacao(descricao: String) -> Erro {
  ErroComunicacao(ComunicacaoTransitoria, descricao)
}

pub fn sessao_whatsapp(descricao: String) -> Erro {
  ErroComunicacao(SessaoWhatsappIndisponivel, descricao)
}

pub fn entrega_recusada(descricao: String) -> Erro {
  ErroComunicacao(EntregaRecusada, descricao)
}

pub fn ia_transitoria(descricao: String) -> Erro {
  ErroIA(IATransitoria, descricao)
}

pub fn ia_servico(descricao: String) -> Erro {
  ErroIA(IAServicoIndisponivel, descricao)
}

pub fn ia_invalida(descricao: String) -> Erro {
  ErroIA(IARequisicaoInvalida, descricao)
}

pub fn conteudo_recusado(motivo: String) -> Erro {
  ErroConteudoRecusado(motivo)
}

pub fn e_conteudo_recusado(erro: Erro) -> Bool {
  case erro {
    ErroConteudoRecusado(_) -> True
    _ -> False
  }
}

pub fn ia_status(provedor: String, status: Int) -> Erro {
  case status {
    429 -> ErroIA(IATransitoria, "rate limit " <> provedor)
    503 -> ErroIA(IATransitoria, provedor <> " retornou status 503")
    s if s >= 500 ->
      ErroIA(
        IAServicoIndisponivel,
        provedor <> " retornou status " <> int.to_string(s),
      )
    s ->
      ErroIA(
        IARequisicaoInvalida,
        provedor <> " retornou status " <> int.to_string(s),
      )
  }
}

pub fn upload_servico(descricao: String) -> Erro {
  ErroUpload(UploadServicoIndisponivel, descricao)
}

pub fn upload_invalido(descricao: String) -> Erro {
  ErroUpload(UploadRequisicaoInvalida, descricao)
}

pub fn ia_permite_retentativa(erro: Erro) -> Bool {
  case erro {
    ErroIA(IATransitoria, _) | ErroComunicacao(ComunicacaoTransitoria, _) ->
      True
    _ -> False
  }
}

/// Falha do provedor ou do caminho até ele: é o que conta para o disjuntor.
pub fn conta_para_disjuntor(erro: Erro) -> Bool {
  case erro {
    ErroComunicacao(..)
    | ErroTimeout(_)
    | ErroIA(IATransitoria, _)
    | ErroIA(IAServicoIndisponivel, _)
    | ErroUpload(UploadServicoIndisponivel, _) -> True
    _ -> False
  }
}

/// Identifica falhas causadas pela sessão do WhatsApp indisponível.
pub fn e_sessao_indisponivel(erro: Erro) -> Bool {
  case erro {
    ErroComunicacao(SessaoWhatsappIndisponivel, _) -> True
    _ -> False
  }
}

/// Identifica se um erro de entrega é permanente (não deve ser retentado).
pub fn e_entrega_definitiva(erro: Erro) -> Bool {
  case erro {
    ErroValidacao(..)
    | ErroNaoAutorizado
    | ErroComandoDesconhecido(..)
    | ErroComunicacao(EntregaRecusada, _) -> True
    _ -> False
  }
}

pub fn descricao(erro: Erro) -> String {
  case erro {
    ErroComunicacao(_, d) -> "Comunicação: " <> d
    ErroTimeout(op) -> "Timeout em: " <> op
    ErroIA(_, d) -> "IA: " <> d
    ErroConteudoRecusado(m) -> "Conteúdo recusado: " <> m
    ErroBancoDados(d) -> "Banco: " <> d
    ErroValidacao(campo, motivo) -> "Validação [" <> campo <> "]: " <> motivo
    ErroComandoDesconhecido(nome) -> "Comando desconhecido: ." <> nome
    ErroNaoAutorizado -> "Não autorizado"
    ErroMidia(d) -> "Mídia: " <> d
    ErroUpload(_, d) -> "Upload: " <> d
  }
}
