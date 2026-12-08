import adaptadores/spammer_sqlite
import core/anti_spam as core_anti_spam
import core/autorizacao
import core/comando/despachante
import dominio/acao.{BanirChat}
import dominio/config
import dominio/erro
import dominio/id_chat
import dominio/mensagem
import gleam/erlang/process
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import helpers/env
import helpers/fixtures
import helpers/portas_fake
import portas/spammer_porta.{SpammerPorta}
import shell/anti_spam as shell_anti_spam
import shell/tratador/base.{Portas}
import shell/tratador_mensagem
import sqlight

// ---------------------------------------------------------------------------
// Domínio e Core puro
// ---------------------------------------------------------------------------

pub fn alvos_equivalentes_casa_jid_e_telefone_formatado_test() {
  id_chat.alvos_equivalentes(
    "558391286307@s.whatsapp.net",
    "+55 (83) 9128-6307",
  )
  |> should.be_true

  id_chat.alvos_equivalentes("558391286307", "558391286307@s.whatsapp.net")
  |> should.be_true

  id_chat.alvos_equivalentes("558391286307", "5511999990000")
  |> should.be_false
}

pub fn comando_ban_despacha_e_exige_admin_test() {
  let cfg = fixtures.config_padrao()
  let assert Ok([BanirChat(_, "558391286307")]) =
    despachante.executar("ban", " 558391286307 ", cfg)
  let assert Ok([BanirChat(_, "558391286307")]) =
    despachante.executar("banir", "558391286307", cfg)
  let assert Ok([BanirChat(_, "558391286307")]) =
    despachante.executar("bloquear", "558391286307", cfg)

  autorizacao.exige_admin(BanirChat(cfg.chat_id, "558391286307"))
  |> should.be_true
}

pub fn core_banir_silencia_normais_atrasadas_e_sobrevive_limpeza_test() {
  let admin = Some(fixtures.id("tg:123456"))
  let alvo = fixtures.id("558391286307@s.whatsapp.net")
  let estado0 = core_anti_spam.novo_estado()

  let assert Ok(#(estado1, True)) =
    core_anti_spam.banir(estado0, "+55 (83) 9128-6307", admin)
  // Banimento duplicado em formato equivalente retorna False
  let assert Ok(#(_, False)) =
    core_anti_spam.banir(estado1, "558391286307@s.whatsapp.net", admin)

  core_anti_spam.contar_banidos(estado1) |> should.equal(1)
  core_anti_spam.em_quarentena(estado1, alvo, False, 1000) |> should.be_true
  core_anti_spam.em_quarentena(estado1, alvo, True, 1000) |> should.be_true

  let #(_, dec_normal) =
    core_anti_spam.avaliar(estado1, alvo, alvo, admin, 1.0, 1000)
  dec_normal |> should.equal(core_anti_spam.Silenciado(None))

  let #(_, dec_atrasada) =
    core_anti_spam.avaliar_atrasada(estado1, alvo, alvo, admin, 1000)
  dec_atrasada |> should.equal(core_anti_spam.Silenciado(None))

  // Limpeza de inativos não remove banimento permanente
  let estado2 = core_anti_spam.limpar_inativos(estado1, 999_999_999, 1000)
  core_anti_spam.esta_banido(estado2, alvo, alvo) |> should.be_true

  // Desbloquear remove o banimento permanente mesmo com outro formato
  let #(estado3, liberado) = core_anti_spam.desbloquear(estado2, "558391286307")
  liberado |> should.be_true
  core_anti_spam.esta_banido(estado3, alvo, alvo) |> should.be_false
  core_anti_spam.contar_banidos(estado3) |> should.equal(0)
}

pub fn core_nao_permite_banir_admin_test() {
  let admin = Some(fixtures.id("tg:123456"))
  let estado = core_anti_spam.novo_estado()
  core_anti_spam.banir(estado, "tg:123456", admin) |> should.be_error
  core_anti_spam.banir(estado, "123456", admin) |> should.be_error
  core_anti_spam.banir(estado, "   ", admin) |> should.be_error
}

pub fn core_novo_estado_com_banidos_hidrata_test() {
  let alvo = fixtures.id("558391286307@s.whatsapp.net")
  let estado =
    core_anti_spam.novo_estado_com_banidos([
      "558391286307",
      " 558391286307@s.whatsapp.net ",
      "",
    ])
  core_anti_spam.contar_banidos(estado) |> should.equal(1)
  core_anti_spam.esta_banido(estado, alvo, alvo) |> should.be_true
}

// ---------------------------------------------------------------------------
// Persistência SQLite
// ---------------------------------------------------------------------------

pub fn spammer_sqlite_banir_listar_e_desbanir_test() {
  let assert Ok(conn) = sqlight.open(":memory:")
  let porta = spammer_sqlite.criar(conn)

  porta.listar_banidos() |> should.equal(Ok([]))
  porta.banir("558391286307@s.whatsapp.net", "abuso") |> should.equal(Ok(Nil))
  porta.listar_banidos() |> should.equal(Ok(["558391286307@s.whatsapp.net"]))

  // Desbanir usando apenas o telefone remove a linha salva com @s.whatsapp.net
  porta.desbanir("+55 (83) 9128-6307") |> should.equal(Ok(True))
  porta.listar_banidos() |> should.equal(Ok([]))
  porta.desbanir("558391286307") |> should.equal(Ok(False))
}

// ---------------------------------------------------------------------------
// Integração Shell (/ban e /unban ponta a ponta)
// ---------------------------------------------------------------------------

pub fn comando_ban_e_unban_ponta_a_ponta_com_sqlite_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "123456")
  let assert Ok(conn) = sqlight.open(":memory:")
  let spammers_p = spammer_sqlite.criar(conn)
  let admin_id = fixtures.id("tg:123456")
  let assert Ok(as_actor) = shell_anti_spam.iniciar(Some(admin_id))

  let envios = process.new_subject()
  let cfg = config.Config(..fixtures.config_padrao(), chat_id: admin_id)
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
      anti_spam: as_actor,
      spammers: spammers_p,
    )

  // 1. Admin executa /ban
  let msg_ban =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("ban", "558391286307@s.whatsapp.net"),
      chat_id: admin_id,
      remetente: admin_id,
    )
  tratador_mensagem.tratar(msg_ban, portas) |> should.be_ok
  let assert Ok(#(_, resp_ban)) = process.receive(envios, 1000)
  string.contains(resp_ban, "banido permanentemente") |> should.be_true
  spammers_p.listar_banidos()
  |> should.equal(Ok(["558391286307@s.whatsapp.net"]))

  // 2. Mensagem do usuário banido é descartada silenciosamente
  let abusador = fixtures.id("558391286307@s.whatsapp.net")
  shell_anti_spam.verificar(as_actor, abusador, abusador, mensagem.Texto("oi"))
  |> should.equal(core_anti_spam.Silenciado(None))

  // 3. Admin executa /unban só com os dígitos
  let msg_unban =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("unban", "558391286307"),
      chat_id: admin_id,
      remetente: admin_id,
    )
  tratador_mensagem.tratar(msg_unban, portas) |> should.be_ok
  let assert Ok(#(_, resp_unban)) = process.receive(envios, 1000)
  string.contains(resp_unban, "desbloqueado com sucesso") |> should.be_true
  spammers_p.listar_banidos() |> should.equal(Ok([]))
  shell_anti_spam.verificar(as_actor, abusador, abusador, mensagem.Texto("oi"))
  |> should.equal(core_anti_spam.Permitido)
}

pub fn comando_ban_faz_rollback_se_sqlite_falhar_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "123456")
  let admin_id = fixtures.id("tg:123456")
  let assert Ok(as_actor) = shell_anti_spam.iniciar(Some(admin_id))
  let envios = process.new_subject()
  let cfg = config.Config(..fixtures.config_padrao(), chat_id: admin_id)
  let spammers_falha =
    SpammerPorta(..portas_fake.spammer_noop(), banir: fn(_, _) {
      Error(erro.ErroBancoDados("disco cheio"))
    })
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
      anti_spam: as_actor,
      spammers: spammers_falha,
    )

  let msg_ban =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("ban", "558391286307"),
      chat_id: admin_id,
      remetente: admin_id,
    )
  tratador_mensagem.tratar(msg_ban, portas) |> should.be_ok
  let assert Ok(#(_, resp)) = process.receive(envios, 1000)
  string.contains(resp, "Falha ao persistir") |> should.be_true
  shell_anti_spam.contar_banidos(as_actor) |> should.equal(Ok(0))
}

pub fn comando_ban_bloqueado_para_nao_admin_test() {
  use <- env.com_variavel("TELEGRAM_ADMIN_CHAT_ID", "123456")
  let envios = process.new_subject()
  let user_id = fixtures.id("5511999990000@s.whatsapp.net")
  let cfg = config.Config(..fixtures.config_padrao(), chat_id: user_id)
  let portas =
    Portas(
      ..portas_fake.portas_ok(cfg, "unused"),
      mensageiro: portas_fake.mensageiro_capturar(envios),
    )
  let msg =
    mensagem.Mensagem(
      ..fixtures.mensagem_comando("ban", "558391286307"),
      chat_id: user_id,
      remetente: user_id,
    )
  tratador_mensagem.tratar(msg, portas) |> should.be_ok
  let assert Ok(#(_, resp)) = process.receive(envios, 1000)
  string.contains(resp, "restrito ao administrador") |> should.be_true
}
