// Porta para as operações da ponte whatsmeow além do envio de mensagens:
// estado da sessão, pareamento, reset e busca de páginas com DNS fixado.

import dominio/erro.{type Erro}
import dominio/mensagem.{type Mensagem}
import gleam/option.{type Option}

/// Cabeçalho com o segredo compartilhado (BRIDGE_TOKEN), nos dois sentidos:
/// Gleam → ponte e ponte → webhooks do Gleam.
pub const cabecalho_token = "x-amelie-bridge-token"

pub type StatusPonte {
  StatusPonte(conectado: Bool, logado: Bool, telefone: Option(String))
}

pub type PontePorta {
  PontePorta(
    checar_status: fn() -> Result(StatusPonte, Erro),
    // pedir_codigo_pareamento(telefone) -> código de pareamento
    pedir_codigo_pareamento: fn(String) -> Result(String, Erro),
    // resetar_sessao(telefone); telefone vazio só desconecta
    resetar_sessao: fn(String) -> Result(Nil, Erro),
    buscar_pagina: fn(String) -> Result(String, Erro),
  )
}

/// Mensagem recebida da ponte. `arquivo` aponta para a mídia que a ponte
/// gravou no spool e que ainda precisa ser lida para preencher `msg.corpo`.
pub type Webhook {
  Webhook(msg: Mensagem, arquivo: Option(String))
}

/// Mudança de estado da conexão do WhatsApp, avisada pela ponte.
pub type EventoPonte {
  CodigoPareamentoGerado(telefone: String, codigo: String)
  WhatsappCaiu(motivo: String)
  WhatsappVoltou
}
