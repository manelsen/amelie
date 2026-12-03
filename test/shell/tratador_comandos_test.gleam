// Testes de integração do shell para comandos.
// Verificam que o handler executa corretamente SalvarConfig e LimparHistorico.

import dominio/config
import dominio/mensagem
import dominio/spammer.{ResumoSpammer}
import gleam/erlang/process
import gleam/string
import gleeunit/should
import helpers/env
import helpers/fixtures
import helpers/portas_fake
import portas/ponte_porta.{type PontePorta, PontePorta, StatusPonte}
import portas/spammer_porta.{SpammerPorta}
import shell/fila_midia
import shell/metricas
import shell/tratador/base.{Portas}
import shell/tratador_mensagem

fn fila() {
  let assert Ok(f) = fila_midia.iniciar_todas()
  f
}

fn met() {
  let assert Ok(m) = metricas.iniciar()
  m
}

fn spam() {
  portas_fake.anti_spam_ok()
}

pub fn audio_off_persiste_config_test() {
  let ref = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_ok(),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_capturar(ref),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("audio", "off")
  let _ = tratador_mensagem.tratar(msg, portas)

  let assert Ok(nova_cfg): Result(config.Config, _) = process.receive(ref, 1000)
  nova_cfg.audio_ativo |> should.be_false
}

pub fn audio_on_persiste_config_test() {
  let ref = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_ok(),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_capturar(ref),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("audio", "on")
  let _ = tratador_mensagem.tratar(msg, portas)

  let assert Ok(nova_cfg): Result(config.Config, _) = process.receive(ref, 1000)
  nova_cfg.audio_ativo |> should.be_true
}

pub fn audio_toggle_sem_argumento_persiste_config_test() {
  let ref = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_ok(),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_capturar(ref),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  // config_padrao tem audio_ativo: True; sem argumento, alterna para False
  let msg = fixtures.mensagem_comando("audio", "")
  let _ = tratador_mensagem.tratar(msg, portas)

  let assert Ok(nova_cfg): Result(config.Config, _) = process.receive(ref, 1000)
  nova_cfg.audio_ativo |> should.be_false
}

pub fn reset_limpa_historico_test() {
  let ref = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_ok(),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_ok(fixtures.config_padrao()),
      historico: portas_fake.historico_capturar_limpezas(ref),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("reset", "")
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(chat_id) = process.receive(ref, 1000)
  chat_id |> should.equal(fixtures.chat_id())
}

pub fn cego_persiste_config_test() {
  let ref = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_ok(),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_capturar(ref),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("cego", "")
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(nova_cfg): Result(config.Config, _) = process.receive(ref, 1000)
  nova_cfg.imagem_ativo |> should.be_true
  nova_cfg.audio_ativo |> should.be_true
}

// Testes para novos comandos

pub fn longo_persiste_config_test() {
  let ref = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_ok(),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_capturar(ref),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("longo", "")
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(nova_cfg): Result(config.Config, _) = process.receive(ref, 1000)
  nova_cfg.modo_descricao |> should.equal(config.Longo)
}

pub fn curto_persiste_config_test() {
  let ref = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_ok(),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_capturar(ref),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("curto", "")
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(nova_cfg): Result(config.Config, _) = process.receive(ref, 1000)
  nova_cfg.modo_descricao |> should.equal(config.Curto)
}

pub fn legenda_on_persiste_config_test() {
  let ref = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_ok(),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_capturar(ref),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("legenda", "on")
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(nova_cfg): Result(config.Config, _) = process.receive(ref, 1000)
  nova_cfg.legenda_ativo |> should.be_true
}

pub fn parear_bloqueado_para_nao_admin_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "424242")
  let ref_envio = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_capturar(ref_envio),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_ok(
        config.Config(
          ..fixtures.config_padrao(),
          chat_id: fixtures.id("tg:111222"),
        ),
      ),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("parear", ""),
      chat_id: fixtures.id("tg:111222"),
      remetente: fixtures.id("tg:111222"),
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(#(chat_id, texto)) = process.receive(ref_envio, 1000)
  chat_id |> should.equal(fixtures.id("tg:111222"))
  string.contains(texto, "restrito ao administrador") |> should.be_true
}

pub fn status_bloqueado_para_nao_admin_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "424242")
  let ref_envio = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_capturar(ref_envio),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_ok(
        config.Config(
          ..fixtures.config_padrao(),
          chat_id: fixtures.id("tg:111222"),
        ),
      ),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("status", ""),
      chat_id: fixtures.id("tg:111222"),
      remetente: fixtures.id("tg:111222"),
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(#(chat_id, texto)) = process.receive(ref_envio, 1000)
  chat_id |> should.equal(fixtures.id("tg:111222"))
  string.contains(texto, "restrito ao administrador") |> should.be_true
}

pub fn status_permitido_para_admin_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "424242")
  let ref_envio = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_capturar(ref_envio),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_ok(
        config.Config(
          ..fixtures.config_padrao(),
          chat_id: fixtures.id("tg:424242"),
        ),
      ),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("status", ""),
      chat_id: fixtures.id("tg:424242"),
      remetente: fixtures.id("tg:424242"),
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(#(chat_id, texto)) = process.receive(ref_envio, 1000)
  chat_id |> should.equal(fixtures.id("tg:424242"))
  string.contains(texto, "Painel Administrativo") |> should.be_true
  string.contains(texto, "BEAM") |> should.be_true
}

pub fn reset_whatsapp_bloqueado_para_nao_admin_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "424242")
  let ref_envio = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_capturar(ref_envio),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_ok(
        config.Config(
          ..fixtures.config_padrao(),
          chat_id: fixtures.id("tg:111222"),
        ),
      ),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("reset_whatsapp", ""),
      chat_id: fixtures.id("tg:111222"),
      remetente: fixtures.id("tg:111222"),
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(#(chat_id, texto)) = process.receive(ref_envio, 1000)
  chat_id |> should.equal(fixtures.id("tg:111222"))
  string.contains(texto, "restrito ao administrador") |> should.be_true
}

pub fn reset_whatsapp_permitido_para_admin_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "424242")
  let ref_envio = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_capturar(ref_envio),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_ok(
        config.Config(
          ..fixtures.config_padrao(),
          chat_id: fixtures.id("tg:424242"),
        ),
      ),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("reset_whatsapp", "5531999990000"),
      chat_id: fixtures.id("tg:424242"),
      remetente: fixtures.id("tg:424242"),
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(#(chat_id, texto)) = process.receive(ref_envio, 1000)
  chat_id |> should.equal(fixtures.id("tg:424242"))
  // Como o bridge local não está rodando nesta porta nos testes unitários,
  // ou responde que falhou a conexão ou responde iniciado
  {
    string.contains(texto, "Reset do WhatsApp iniciado")
    || string.contains(texto, "Falha ao solicitar reset")
  }
  |> should.be_true
}

pub fn resumo_historico_curto_avisa_usuario_test() {
  let ref_envio = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_capturar(ref_envio),
      despachante_ia: portas_fake.despachante_ia_ok("ok"),
      config: portas_fake.config_ok(fixtures.config_padrao()),
      historico: portas_fake.historico_vazio(),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("resumo", "")
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(#(_chat_id, texto)) = process.receive(ref_envio, 1000)
  string.contains(texto, "Ainda não há mensagens suficientes") |> should.be_true
}

pub fn admin_exige_remetente_chat_privado_e_configuracao_test() {
  verificar_reset_bloqueado("424242", "tg:424242", "tg:111222")
  verificar_reset_bloqueado("424242", "tg:111222", "tg:424242")
  verificar_reset_bloqueado("", "tg:924255495", "tg:924255495")
}

pub fn admin_em_grupo_nao_recebe_resposta_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "424242")
  let envios = process.new_subject()
  let cfg =
    config.Config(..fixtures.config_padrao(), chat_id: fixtures.id("tg:424242"))
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("reset_whatsapp", ""),
      chat_id: fixtures.id("tg:424242"),
      remetente: fixtures.id("tg:424242"),
      em_grupo: True,
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok
  process.receive(envios, 200) |> should.equal(Error(Nil))
}

fn verificar_reset_bloqueado(admin: String, chat: String, remetente: String) {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", admin)
  let envios = process.new_subject()
  let cfg =
    config.Config(..fixtures.config_padrao(), chat_id: fixtures.id(chat))
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("reset_whatsapp", ""),
      chat_id: fixtures.id(chat),
      remetente: fixtures.id(remetente),
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok
  let assert Ok(#(_, texto)) = process.receive(envios, 1000)
  string.contains(texto, "restrito ao administrador") |> should.be_true
}

pub fn resumo_historico_com_turnos_gera_resumo_test() {
  let ref_envio = process.new_subject()
  let portas =
    Portas(
      mensageiro: portas_fake.mensageiro_capturar(ref_envio),
      despachante_ia: portas_fake.despachante_ia_ok(
        "Discussão sobre tarefas e decisões.",
      ),
      config: portas_fake.config_ok(fixtures.config_padrao()),
      historico: portas_fake.historico_com(fixtures.historico_com_turnos()),
      fila: fila(),
      prompts: portas_fake.prompt_noop(),
      metricas: met(),
      usuarios: portas_fake.usuario_noop(),
      grupos: portas_fake.grupo_noop(),
      transacoes: portas_fake.transacao_noop(),
      provedores_config: portas_fake.provedores_config_ok(),
      anti_spam: spam(),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg = fixtures.mensagem_comando("resumo", "")
  tratador_mensagem.tratar(msg, portas) |> should.be_ok

  let assert Ok(#(_chat_id, texto)) = process.receive(ref_envio, 1000)
  string.contains(texto, "Resumo da conversa:") |> should.be_true
  string.contains(texto, "Discussão sobre tarefas e decisões.")
  |> should.be_true
}

pub fn spammers_rejeita_nao_admin_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "999")
  let envios = process.new_subject()
  let cfg =
    config.Config(..fixtures.config_padrao(), chat_id: fixtures.id("tg:111"))
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("spammers", ""),
      chat_id: fixtures.id("tg:111"),
      remetente: fixtures.id("tg:111"),
      em_grupo: False,
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok
  let assert Ok(#(_, texto)) = process.receive(envios, 1000)
  string.contains(texto, "restrito ao administrador") |> should.be_true
}

pub fn spammers_admin_lista_registros_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "123456")
  let envios = process.new_subject()
  let cfg =
    config.Config(..fixtures.config_padrao(), chat_id: fixtures.id("tg:123456"))
  let spammer_fake =
    SpammerPorta(
      registrar: fn(_, _, _, _, _) { Ok(Nil) },
      listar_recentes: fn(_) { Ok([]) },
      listar_top: fn(_) {
        Ok([
          ResumoSpammer(
            telefone: "+55 (11) 99999-8888",
            total_incidentes: 4,
            ultimo_strike: 3,
            ultimo_incidente_em: 1_700_000_000,
          ),
        ])
      },
      contar: fn() { Ok(1) },
    )
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
      spammers: spammer_fake,
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("spammers", ""),
      chat_id: fixtures.id("tg:123456"),
      remetente: fixtures.id("tg:123456"),
      em_grupo: False,
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok
  let assert Ok(#(_, texto)) = process.receive(envios, 1000)
  string.contains(texto, "Spammers Registrados (Top 10)") |> should.be_true
  string.contains(texto, "+55 (11) 99999-8888") |> should.be_true
  string.contains(texto, "4 ocorrência(s)") |> should.be_true
}

pub fn spammers_admin_lista_vazia_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "123456")
  let envios = process.new_subject()
  let cfg =
    config.Config(..fixtures.config_padrao(), chat_id: fixtures.id("tg:123456"))
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
      spammers: portas_fake.spammer_noop(),
      video_contexto: portas_fake.video_contexto_noop(),
      ponte: portas_fake.ponte_inacessivel(),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("spammers", ""),
      chat_id: fixtures.id("tg:123456"),
      remetente: fixtures.id("tg:123456"),
      em_grupo: False,
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok
  let assert Ok(#(_, texto)) = process.receive(envios, 1000)
  string.contains(texto, "Nenhum incidente registrado") |> should.be_true
}

fn executar_como_admin(comando: String, args: String, ponte: PontePorta) {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "424242")
  let envios = process.new_subject()
  let cfg =
    config.Config(..fixtures.config_padrao(), chat_id: fixtures.id("tg:424242"))
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
      ponte: ponte,
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando(comando, args),
      chat_id: fixtures.id("tg:424242"),
      remetente: fixtures.id("tg:424242"),
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok
  let assert Ok(#(_, texto)) = process.receive(envios, 1000)
  texto
}

pub fn status_mostra_whatsapp_conectado_test() {
  executar_como_admin(
    "status",
    "",
    portas_fake.ponte_com_status(StatusPonte(conectado: True, logado: True)),
  )
  |> string.contains("🟢 Conectado")
  |> should.be_true
}

pub fn status_mostra_whatsapp_desconectado_quando_logado_mas_offline_test() {
  let texto =
    executar_como_admin(
      "status",
      "",
      portas_fake.ponte_com_status(StatusPonte(conectado: False, logado: True)),
    )
  string.contains(texto, "🟡 Desconectado (sessão autenticada, reconectando)")
  |> should.be_true
}

pub fn parear_com_whatsapp_desconectado_mas_logado_pede_codigo_test() {
  let ponte =
    PontePorta(
      ..portas_fake.ponte_com_status(StatusPonte(conectado: False, logado: True)),
      pedir_codigo_pareamento: fn(telefone) {
        telefone |> should.equal("5531999990000")
        Ok("WXYZ-5678")
      },
    )
  executar_como_admin("parear", "5531999990000", ponte)
  |> string.contains("WXYZ-5678")
  |> should.be_true
}

pub fn parear_com_whatsapp_conectado_nao_pede_codigo_test() {
  let ponte =
    PontePorta(
      ..portas_fake.ponte_com_status(StatusPonte(conectado: True, logado: True)),
      pedir_codigo_pareamento: fn(_) { panic as "não deveria pedir código" },
    )
  executar_como_admin("parear", "5531999990000", ponte)
  |> string.contains("já está conectado")
  |> should.be_true
}

pub fn parear_com_numero_entrega_codigo_test() {
  let ponte =
    PontePorta(
      ..portas_fake.ponte_com_status(StatusPonte(conectado: True, logado: False)),
      pedir_codigo_pareamento: fn(telefone) {
        telefone |> should.equal("5531999990000")
        Ok("ABCD-1234")
      },
    )
  executar_como_admin("parear", "5531999990000", ponte)
  |> string.contains("ABCD-1234")
  |> should.be_true
}
