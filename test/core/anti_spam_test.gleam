// test/core/anti_spam_test.gleam
// Testes unitários puros para a lógica de rate limiting e anti-spam.

import core/anti_spam.{
  AvisoLimite, Descartado, Permitido, Silenciado, avaliar, contar_silenciados,
  desbloquear, extrair_telefone, formatar_identificador,
  formatar_numero_telefone, limpar_inativos, novo_estado, peso_mensagem,
}
import dominio/mensagem.{Audio, Comando, Imagem, MidiaIndisponivel, Texto, Video}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import helpers/fixtures

pub fn admin_totalmente_isento_test() {
  let estado = novo_estado()
  let agora = 1_000_000

  // Admin enviando 10 mensagens instantâneas seguidas
  let #(estado2, dec1) =
    avaliar(
      estado,
      fixtures.id("tg:12345"),
      fixtures.id("tg:12345"),
      Some(fixtures.id("tg:12345")),
      1.0,
      agora,
    )
  dec1 |> should.equal(Permitido)

  let #(_estado3, dec2) =
    avaliar(
      estado2,
      fixtures.id("tg:12345"),
      fixtures.id("tg:12345"),
      Some(fixtures.id("tg:12345")),
      10.0,
      agora,
    )
  dec2 |> should.equal(Permitido)
}

pub fn burst_natural_4_mensagens_permitido_test() {
  let estado = novo_estado()
  let t0 = 1_000_000

  // 1ª msg
  let #(e1, d1) =
    avaliar(
      estado,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0,
    )
  d1 |> should.equal(Permitido)

  // 2ª msg (1s depois)
  let #(e2, d2) =
    avaliar(
      e1,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 1000,
    )
  d2 |> should.equal(Permitido)

  // 3ª msg (2s depois)
  let #(e3, d3) =
    avaliar(
      e2,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 2000,
    )
  d3 |> should.equal(Permitido)

  // 4ª msg (2.5s depois)
  let #(_e4, d4) =
    avaliar(
      e3,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 2500,
    )
  d4 |> should.equal(Permitido)
}

pub fn strike1_acionado_ao_esgotar_tokens_test() {
  let id = fixtures.id("user_1@c.us")
  let t0 = 1_000_000
  // Gasta o balde inteiro e manda mais uma mensagem logo depois.
  let #(e1, d1) = avaliar(novo_estado(), id, id, None, anti_spam.max_tokens, t0)
  d1 |> should.equal(Permitido)
  let #(_e2, d2) = avaliar(e1, id, id, None, 1.0, t0 + 1000)
  case d2 {
    AvisoLimite(motivo, nivel) -> {
      motivo |> should.not_equal("")
      nivel |> should.equal(1)
    }
    _ -> panic as "esperava AvisoLimite no Strike 1"
  }
}

pub fn recuperacao_apos_aguardar_cooldown_test() {
  let estado = novo_estado()
  let t0 = 1_000_000

  // Esgota tokens
  let #(e1, _) =
    avaliar(
      estado,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      anti_spam.max_tokens,
      t0,
    )
  let #(e2, d2) =
    avaliar(
      e1,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 100,
    )
  case d2 {
    AvisoLimite(_, _) -> Nil
    _ -> panic as "esperava AvisoLimite"
  }

  // Usuário respeita e aguarda 35 segundos (> 30s de cooldown)
  // Recarga: 35s * 0.0833 = ~2.91 tokens disponíveis
  let #(_e3, d3) =
    avaliar(
      e2,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 35_100,
    )
  d3 |> should.equal(Permitido)
}

pub fn reincidencia_durante_cooldown_escala_para_strike2_test() {
  let estado = novo_estado()
  let t0 = 1_000_000

  // Esgota e entra no Strike 1 (cooldown de 30s)
  let #(e1, _) =
    avaliar(
      estado,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      anti_spam.max_tokens,
      t0,
    )
  let #(e2, _) =
    avaliar(
      e1,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 100,
    )

  // Usuário NÃO espera e manda msg 5s depois (ainda dentro dos 30s)
  let #(e3, d3) =
    avaliar(
      e2,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 5000,
    )
  case d3 {
    AvisoLimite(motivo, nivel) -> {
      // Aviso de Strike 2 (pausa de 5 minutos)
      motivo |> should.not_equal("")
      nivel |> should.equal(2)
    }
    _ -> panic as "esperava AvisoLimite de Strike 2"
  }

  // Usuário insiste novamente durante os 5 minutos -> escala para Strike 3 (Quarentena/Jail)
  let #(e4, d4) =
    avaliar(
      e3,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 10_000,
    )
  case d4 {
    Silenciado(notificar_admin) -> {
      notificar_admin |> should.be_some
    }
    _ -> panic as "esperava Silenciado com notificação no Strike 3"
  }

  // Próximas mensagens no Strike 3 devem ser blackhole total (sem alertar admin novamente)
  let #(_e5, d5) =
    avaliar(
      e4,
      fixtures.id("user_1@c.us"),
      fixtures.id("user_1@c.us"),
      None,
      1.0,
      t0 + 15_000,
    )
  case d5 {
    Silenciado(None) -> Nil
    _ -> panic as "esperava Silenciado silencioso (blackhole)"
  }
}

/// Manda `limite_msgs_flood` textos, 100 ms um do outro, e devolve o estado
/// e a última decisão.
fn rajada_de_texto(estado, id, t0) {
  list.fold(
    de_1_a(anti_spam.limite_msgs_flood),
    #(estado, Permitido),
    fn(acc, i) { avaliar(acc.0, id, id, None, 0.5, t0 + i * 100) },
  )
}

pub fn flood_volumetrico_aciona_strike3_imediatamente_test() {
  let id = fixtures.id("bot_spammer@c.us")
  let #(_, ultima) = rajada_de_texto(novo_estado(), id, 1_000_000)
  case ultima {
    Silenciado(Some(alerta)) -> alerta |> should.not_equal("")
    _ -> panic as "esperava Silenciado imediato por flood volumétrico"
  }
}

pub fn texto_picado_abaixo_do_limite_nao_e_flood_test() {
  let id = fixtures.id("picado@c.us")
  let t0 = 1_000_000
  let #(_, ultima) =
    list.fold(
      de_1_a(anti_spam.limite_msgs_flood - 1),
      #(novo_estado(), Permitido),
      fn(acc, i) { avaliar(acc.0, id, id, None, 1.0, t0 + i * 100) },
    )
  ultima |> should.equal(Permitido)
}

pub fn peso_midia_consome_mais_tokens_test() {
  peso_mensagem(Video(caminho_temp: "/tmp/v.mp4", mime: "video/mp4"))
  |> should.equal(5.0)
  peso_mensagem(mensagem.Documento(
    dados: <<>>,
    mime: "application/pdf",
    nome: "doc.pdf",
  ))
  |> should.equal(3.0)
  peso_mensagem(Texto(string.repeat("a", 1501)))
  |> should.equal(3.0)
  // Foto, áudio e texto curto pesam 1.0.
  peso_mensagem(Audio(dados: <<>>, mime: "audio/ogg"))
  |> should.equal(1.0)
  peso_mensagem(Imagem(dados: <<>>, mime: "image/jpeg"))
  |> should.equal(1.0)
  peso_mensagem(Texto("olá"))
  |> should.equal(1.0)

  // Três vídeos seguidos cabem no balde de 10; o quarto fica adiado.
  let id = fixtures.id("user_v@c.us")
  let t0 = 1_000_000
  let video = fn(estado, t) {
    anti_spam.avaliar_carga(estado, id, id, None, 3.0, False, t)
  }
  let #(e1, d1) = video(novo_estado(), t0)
  let #(e2, d2) = video(e1, t0 + 100)
  let #(e3, d3) = video(e2, t0 + 200)
  let #(_e4, d4) = video(e3, t0 + 300)
  [d1, d2, d3] |> should.equal([Permitido, Permitido, Permitido])
  // Sobra 1 token (mais a recarga de 0,3 s); faltam ~2 para o vídeo.
  case d4 {
    anti_spam.Adiar(espera_ms: espera, avisar: True) ->
      { espera > 11_000 && espera <= 12_000 } |> should.be_true
    _ -> panic as "esperava Adiar no quarto vídeo seguido"
  }
}

pub fn desbloquear_chat_limpa_estado_test() {
  let estado = novo_estado()
  let t0 = 1_000_000

  // Coloca user em Strike 1
  let #(e1, _) =
    avaliar(
      estado,
      fixtures.id("user_bloqueado@c.us"),
      fixtures.id("user_bloqueado@c.us"),
      None,
      anti_spam.max_tokens,
      t0,
    )
  let #(e2, _) =
    avaliar(
      e1,
      fixtures.id("user_bloqueado@c.us"),
      fixtures.id("user_bloqueado@c.us"),
      None,
      1.0,
      t0 + 100,
    )

  // Admin executa desbloqueio
  let #(e3, ok) = desbloquear(e2, "user_bloqueado@c.us")
  ok |> should.be_true

  // Agora user_bloqueado está limpo e pode falar de novo
  let #(_e4, d4) =
    avaliar(
      e3,
      fixtures.id("user_bloqueado@c.us"),
      fixtures.id("user_bloqueado@c.us"),
      None,
      1.0,
      t0 + 200,
    )
  d4 |> should.equal(Permitido)
}

pub fn contar_silenciados_e_limpar_inativos_test() {
  let t0 = 1_000_000
  let normal = fixtures.id("normal@c.us")
  let #(e1, _) = avaliar(novo_estado(), normal, normal, None, 1.0, t0)

  // Spammer aciona strike 3 por flood
  let #(e2, _) = rajada_de_texto(e1, fixtures.id("spammer@c.us"), t0)
  let fim = t0 + anti_spam.limite_msgs_flood * 100

  contar_silenciados(e2, fim + 100)
  |> should.equal(1)

  // Limpeza de inativos enquanto a quarentena está ativa preserva o registro
  let e_limpo = limpar_inativos(e2, fim + 10_000, 3_600_000)
  contar_silenciados(e_limpo, fim + 10_000)
  |> should.equal(1)
}

pub fn extrair_telefone_test() {
  // Chat privado WhatsApp
  extrair_telefone(fixtures.id("5511999998888@s.whatsapp.net"))
  |> should.equal("+55 (11) 99999-8888")

  // Remetente com dispositivo
  extrair_telefone(fixtures.id("5521988887777:2@s.whatsapp.net"))
  |> should.equal("+55 (21) 98888-7777")

  // Fixo WhatsApp BR
  extrair_telefone(fixtures.id("553133334444@s.whatsapp.net"))
  |> should.equal("+55 (31) 3333-4444")

  // LID
  extrair_telefone(fixtures.id("123456789@lid"))
  |> should.equal("LID: 123456789")

  // Telegram
  extrair_telefone(fixtures.id("tg:987654321"))
  |> should.equal("Telegram: 987654321")
}

pub fn desbloquear_aceita_telefone_ou_id_completo_test() {
  let t0 = 1_000_000
  let wa = fixtures.id("5531999990000@s.whatsapp.net")
  let tg = fixtures.id("tg:987654321")
  let #(e1, _) = avaliar(novo_estado(), wa, wa, None, 4.0, t0)
  let #(e2, _) = avaliar(e1, tg, tg, None, 4.0, t0)

  // Como o exemplo da ajuda: só o número, com ou sem pontuação
  let #(e3, ok) = desbloquear(e2, "+55 (31) 99999-0000")
  ok |> should.be_true
  let #(e4, ok) = desbloquear(e3, "5531999990000")
  ok |> should.be_false

  let #(_, ok) = desbloquear(e4, "tg:987654321")
  ok |> should.be_true

  desbloquear(e2, "123") |> should.equal(#(e2, False))
}

pub fn formatar_identificador_e_numero_test() {
  // Celular BR (13 dígitos)
  formatar_identificador(fixtures.id("5511999998888@s.whatsapp.net"))
  |> should.equal("+55 (11) 99999-8888")

  // Fixo BR (12 dígitos)
  formatar_identificador(fixtures.id("553133334444@c.us"))
  |> should.equal("+55 (31) 3333-4444")

  // LID
  formatar_identificador(fixtures.id("123456789@lid"))
  |> should.equal("LID: 123456789")

  // Telegram
  formatar_identificador(fixtures.id("tg:987654321"))
  |> should.equal("Telegram: 987654321")

  // Formatar número puro
  formatar_numero_telefone("5511999998888")
  |> should.equal("+55 (11) 99999-8888")

  formatar_numero_telefone("553133334444")
  |> should.equal("+55 (31) 3333-4444")

  formatar_numero_telefone("14155552671")
  |> should.equal("+14155552671")
}

// ---------------------------------------------------------------------------
// Mensagens atrasadas (enviadas com a Amélie fora do ar)
// ---------------------------------------------------------------------------

pub fn atrasadas_em_lote_nao_sao_rajada_test() {
  let chat = fixtures.id("user_1@c.us")
  let agora = 1_000_000

  // Dez mensagens no mesmo instante: no ritmo normal seria flood (strike 3).
  let #(estado, decisoes) =
    list.fold(list.repeat(Nil, 10), #(novo_estado(), []), fn(acc, _) {
      let #(estado, decisoes) = acc
      let #(estado, decisao) =
        anti_spam.avaliar_atrasada(estado, chat, chat, None, agora)
      #(estado, [decisao, ..decisoes])
    })
  decisoes |> list.all(fn(d) { d == Permitido }) |> should.be_true

  // Nem strike, nem token gasto: a próxima mensagem no horário passa.
  let #(_, decisao) = avaliar(estado, chat, chat, None, 1.0, agora + 1000)
  decisao |> should.equal(Permitido)
}

pub fn atrasada_de_chat_em_quarentena_segue_silenciada_test() {
  let chat = fixtures.id("user_1@c.us")
  let t0 = 1_000_000

  // Flood no horário: strike 3, quarentena de 30 min.
  let #(estado, _) = rajada_de_texto(novo_estado(), chat, t0)

  anti_spam.avaliar_atrasada(estado, chat, chat, None, t0 + 2000).1
  |> should.equal(Silenciado(None))
}

pub fn atrasadas_respeitam_teto_diario_test() {
  let chat = fixtures.id("user_1@c.us")
  let agora = 1_000_000

  let estado =
    list.fold(
      list.repeat(Nil, anti_spam.limite_diario_mensagens),
      novo_estado(),
      fn(estado, _) {
        anti_spam.avaliar_atrasada(estado, chat, chat, None, agora).0
      },
    )

  let #(estado, decisao) =
    anti_spam.avaliar_atrasada(estado, chat, chat, None, agora)
  decisao |> should.equal(AvisoLimite(anti_spam.aviso_limite_diario, 1))
  // Passado o aviso, descarte simples: não é incidente de quarentena.
  anti_spam.avaliar_atrasada(estado, chat, chat, None, agora).1
  |> should.equal(Descartado)
}

pub fn atrasada_do_admin_e_permitida_test() {
  let admin = fixtures.id("tg:12345")
  anti_spam.avaliar_atrasada(novo_estado(), admin, admin, Some(admin), 0).1
  |> should.equal(Permitido)
}

pub fn album_de_fotos_nao_escala_strike_test() {
  let id = fixtures.id("album@c.us")
  let t0 = 1_000_000
  let foto = fn(estado, i) {
    anti_spam.avaliar_carga(estado, id, id, None, 1.0, False, t0 + i * 100)
  }
  // Um álbum de 12 fotos chegando em rajada.
  let #(estado, decisoes) =
    list.fold(de_1_a(12), #(novo_estado(), []), fn(acc, i) {
      let #(e, d) = foto(acc.0, i)
      #(e, [d, ..acc.1])
    })
  let decisoes = list.reverse(decisoes)

  // As 10 primeiras cabem no balde.
  list.take(decisoes, 10)
  |> list.all(fn(d) { d == Permitido })
  |> should.be_true
  // As seguintes ficam adiadas, em ordem; só a primeira traz o aviso.
  case list.drop(decisoes, 10) {
    [
      anti_spam.Adiar(espera_ms: e11, avisar: True),
      anti_spam.Adiar(espera_ms: e12, avisar: False),
    ] -> { e11 < e12 } |> should.be_true
    _ -> panic as "esperava a 11ª e a 12ª fotos adiadas"
  }
  // Nada de strike: o usuário não fez nada de errado.
  anti_spam.strikes_de(estado, id) |> should.equal(0)
}

pub fn midia_alem_da_divida_maxima_volta_ao_strike_test() {
  let id = fixtures.id("enxurrada@c.us")
  let t0 = 1_000_000
  // Tudo no mesmo instante: 10 cabem, 20 ficam adiadas, a 31ª não cabe.
  let #(estado, decisoes) =
    list.fold(de_1_a(31), #(novo_estado(), []), fn(acc, _) {
      let #(e, d) = anti_spam.avaliar_carga(acc.0, id, id, None, 1.0, False, t0)
      #(e, [d, ..acc.1])
    })
  let assert [ultima, penultima, ..] = decisoes
  case penultima {
    anti_spam.Adiar(..) -> Nil
    _ -> panic as "esperava a 30ª foto adiada"
  }
  case ultima {
    AvisoLimite(_, 1) -> Nil
    _ -> panic as "esperava aviso de strike 1 na 31ª foto"
  }
  anti_spam.strikes_de(estado, id) |> should.equal(1)
}

pub fn texto_alem_do_balde_nao_e_adiado_test() {
  // Só mídia fica adiada; texto que passa do balde segue para o strike.
  let id = fixtures.id("texto@c.us")
  let t0 = 1_000_000
  // Esgota as 10 vagas do balde com mídias (não acionam flood de texto).
  let #(estado, _) =
    list.fold(de_1_a(10), #(novo_estado(), Permitido), fn(acc, _) {
      anti_spam.avaliar_carga(acc.0, id, id, None, 1.0, False, t0)
    })
  case anti_spam.avaliar_carga(estado, id, id, None, 1.0, True, t0 + 1).1 {
    AvisoLimite(_, 1) -> Nil
    _ -> panic as "esperava aviso de strike 1 para texto"
  }
}

fn provocar_strike1(
  estado: anti_spam.EstadoAntiSpam,
  id,
  t0: Int,
) -> anti_spam.EstadoAntiSpam {
  // 31 fotos no mesmo instante consomem balde + dívida máxima -> Strike 1.
  let #(e, _) =
    list.fold(de_1_a(31), #(estado, Permitido), fn(acc, _) {
      anti_spam.avaliar_carga(acc.0, id, id, None, 1.0, False, t0)
    })
  e
}

pub fn reincidente_no_strike2_vai_para_quarentena_de_30_min_test() {
  let id = fixtures.id("reincidente@c.us")
  let t0 = 10_000_000
  // Strike 1 (cooldown 30 s).
  let e1 = provocar_strike1(novo_estado(), id, t0)
  // Strike 2 por reincidência após a carência, dentro do cooldown do strike 1.
  let t_s2 = t0 + anti_spam.carencia_reincidencia_ms + 100
  let #(e2, d2) = avaliar(e1, id, id, None, 1.0, t_s2)
  case d2 {
    AvisoLimite(_, 2) -> Nil
    _ -> panic as "esperava strike 2"
  }
  // Cumpre os 5 min de pausa do strike 2, mas volta sem esperar o perdão (10 min).
  let t_volta =
    t_s2
    + anti_spam.cooldown_strike2_ms
    + {
      anti_spam.perdao_strikes_inatividade_ms - anti_spam.cooldown_strike2_ms
    }
    / 2
  // O balde recarregou durante os 5 min (limite 10); estoura o balde em 1 rajada de fotos
  // para acionar reincidência no strike 2 -> strike 3 (30 min de quarentena).
  let #(e3, d3) =
    list.fold(de_1_a(31), #(e2, Permitido), fn(acc, _) {
      anti_spam.avaliar_carga(acc.0, id, id, None, 1.0, False, t_volta)
    })

  case d3 {
    Silenciado(Some(_)) -> Nil
    _ -> panic as "esperava quarentena com alerta ao admin"
  }
  anti_spam.strikes_de(e3, id) |> should.equal(3)
  anti_spam.quarentena_ate_ms(e3, id)
  |> should.equal(t_volta + anti_spam.quarentena_strike3_ms)
}

pub fn flood_de_texto_continua_detectado_e_midia_nao_conta_test() {
  let id = fixtures.id("misto@c.us")
  let t0 = 1_000_000
  // Textos e uma foto no meio: a foto não completa a contagem do flood.
  let #(estado, _) =
    list.fold(
      de_1_a(anti_spam.limite_msgs_flood - 1),
      #(novo_estado(), Permitido),
      fn(acc, i) { avaliar(acc.0, id, id, None, 0.5, t0 + i * 100) },
    )
  let #(_, d) =
    anti_spam.avaliar_carga(estado, id, id, None, 1.0, False, t0 + 950)
  d |> should.equal(Permitido)
}

pub fn midia_indisponivel_nao_conta_para_flood_test() {
  // Álbum cuja leitura falhou chega como rajada de mídias indisponíveis.
  anti_spam.conta_para_flood(MidiaIndisponivel("falha ao ler"))
  |> should.be_false
  anti_spam.conta_para_flood(Texto("oi")) |> should.be_true
  anti_spam.conta_para_flood(Comando("ajuda", "")) |> should.be_true
}

pub fn insistir_na_quarentena_nao_esvazia_o_balde_na_saida_test() {
  let id = fixtures.id("insistente@c.us")
  let t0 = 1_000_000
  let #(estado, _) = rajada_de_texto(novo_estado(), id, t0)
  let fim = anti_spam.quarentena_ate_ms(estado, id)

  // Uma mensagem por minuto durante toda a quarentena: todas descartadas.
  let #(estado, _) =
    list.fold(de_1_a({ fim - t0 } / 60_000), #(estado, Permitido), fn(acc, i) {
      let #(e, d) = avaliar(acc.0, id, id, None, 1.0, t0 + i * 60_000)
      d |> should.equal(Silenciado(None))
      #(e, d)
    })

  // Logo depois da quarentena, a recarga do período conta: a foto passa.
  let #(_, d) = avaliar(estado, id, id, None, 1.0, fim + 1000)
  d |> should.equal(Permitido)
}

/// [1, 2, ..., n]
fn de_1_a(n: Int) -> List(Int) {
  list.index_map(list.repeat(Nil, n), fn(_, i) { i + 1 })
}

pub fn em_quarentena_consulta_sem_mudar_estado_test() {
  let id = fixtures.id("pausado@c.us")
  let t0 = 10_000_000
  let #(estado, _) = rajada_de_texto(novo_estado(), id, t0)
  let fim = anti_spam.quarentena_ate_ms(estado, id)

  anti_spam.em_quarentena(estado, id, False, t0 + 1000) |> should.be_true
  // Passada a pausa, ou chat desconhecido: livre.
  anti_spam.em_quarentena(estado, id, False, fim) |> should.be_false
  anti_spam.em_quarentena(estado, fixtures.id("novo@c.us"), False, t0)
  |> should.be_false
}

pub fn em_quarentena_atrasada_so_conta_strike_3_test() {
  // Como avaliar_atrasada: a pausa dos strikes 1 e 2 não segura atrasadas.
  let t0 = 10_000_000
  let pausa = fixtures.id("pausa@c.us")
  let jaula = fixtures.id("jaula@c.us")
  // Strike 1 em `pausa`.
  let e1 = provocar_strike1(novo_estado(), pausa, t0)
  // Strike 3 em `jaula` por flood volumétrico rápido.
  let #(e2, _) = rajada_de_texto(e1, jaula, t0)

  anti_spam.em_quarentena(e2, pausa, True, t0 + 1000) |> should.be_false
  anti_spam.em_quarentena(e2, jaula, True, t0 + 1000) |> should.be_true
}

pub fn teto_diario_vale_antes_do_strike_com_balde_esgotado_test() {
  // Perto do teto e com a dívida de mídia no limite: a próxima mídia não
  // cabe nem adiada, mas passar do teto não é motivo de strike.
  let id = fixtures.id("no_teto@c.us")
  let inicio_dia = anti_spam.dia_ms
  let folga = anti_spam.limite_diario_mensagens - 30
  // 270 fotos espaçadas de 6s mantêm o balde cheio ao fim, dentro do mesmo dia UTC.
  let #(e_parcial, _) =
    list.fold(de_1_a(folga), #(novo_estado(), Permitido), fn(acc, i) {
      anti_spam.avaliar_carga(
        acc.0,
        id,
        id,
        None,
        1.0,
        False,
        inicio_dia + i * 6000,
      )
    })
  // Mais 30 fotos no mesmo instante consomem as 10 fichas + 20 de dívida máxima (= 300 msgs no dia).
  let t_cheio = inicio_dia + { folga + 1 } * 6000
  let #(estado, _) =
    list.fold(de_1_a(30), #(e_parcial, Permitido), fn(acc, _) {
      anti_spam.avaliar_carga(acc.0, id, id, None, 1.0, False, t_cheio)
    })

  let #(e1, d1) =
    anti_spam.avaliar_carga(estado, id, id, None, 1.0, False, t_cheio)
  d1 |> should.equal(AvisoLimite(anti_spam.aviso_limite_diario, 1))
  let #(e2, d2) = anti_spam.avaliar_carga(e1, id, id, None, 1.0, False, t_cheio)
  d2 |> should.equal(Descartado)

  anti_spam.strikes_de(e2, id) |> should.equal(0)
  // O descarte não mexe na dívida.
  anti_spam.tokens_de(e2, id)
  |> should.equal(0.0 -. anti_spam.divida_maxima_tokens)
}

pub fn cota_diaria_ponderada_por_peso_test() {
  let id = fixtures.id("ponderado@c.us")
  let inicio_dia = anti_spam.dia_ms
  // 20 vídeos (peso 5.0 cada) espaçados de 35s consomem exatamente 100.0 pontos.
  let #(estado, decisoes) =
    list.fold(de_1_a(20), #(novo_estado(), []), fn(acc, i) {
      let #(e, d) =
        anti_spam.avaliar_carga(
          acc.0,
          id,
          id,
          None,
          5.0,
          False,
          inicio_dia + i * 35_000,
        )
      #(e, [d, ..acc.1])
    })
  list.all(decisoes, fn(d) { d == Permitido }) |> should.be_true

  // 21ª mensagem no mesmo dia dispara aviso único do teto diário.
  let t21 = inicio_dia + 21 * 35_000
  let #(e1, d1) = anti_spam.avaliar_carga(estado, id, id, None, 1.0, False, t21)
  d1 |> should.equal(AvisoLimite(anti_spam.aviso_limite_diario, 1))

  // 22ª mensagem no mesmo dia é descartada sem repetir o aviso.
  let #(e2, d2) =
    anti_spam.avaliar_carga(e1, id, id, None, 1.0, False, t21 + 35_000)
  d2 |> should.equal(Descartado)

  // No dia UTC seguinte a cota zera e volta a permitir.
  let #(_, d_amanha) =
    anti_spam.avaliar_carga(
      e2,
      id,
      id,
      None,
      5.0,
      False,
      inicio_dia + anti_spam.dia_ms + 1000,
    )
  d_amanha |> should.equal(Permitido)
}

pub fn strikes_de_conduta_escalam_em_24h_e_zeram_depois_test() {
  let id = fixtures.id("conduta@c.us")
  let t0 = 10_000_000

  // 1ª recusa: aviso seco, sem quarentena.
  let #(e1, d1) =
    anti_spam.registrar_recusa_conteudo(novo_estado(), id, id, None, t0)
  d1
  |> should.equal(AvisoLimite("Desculpe, não posso descrever este conteúdo.", 1))
  anti_spam.quarentena_ate_ms(e1, id) |> should.equal(0)

  // 2ª recusa em 24h: pausa de 30m.
  let #(e2, d2) =
    anti_spam.registrar_recusa_conteudo(e1, id, id, None, t0 + 60_000)
  d2 |> should.equal(AvisoLimite(anti_spam.aviso_conduta_strike2, 2))
  anti_spam.quarentena_ate_ms(e2, id)
  |> should.equal(t0 + 60_000 + anti_spam.pausa_conduta_strike2_ms)

  // 3ª recusa em 24h: blackhole silencioso de 24h + alerta admin.
  let #(e3, d3) =
    anti_spam.registrar_recusa_conteudo(e2, id, id, None, t0 + 120_000)
  case d3 {
    Silenciado(Some(alerta)) -> string.contains(alerta, "24h") |> should.be_true
    _ -> should.fail()
  }
  anti_spam.quarentena_ate_ms(e3, id)
  |> should.equal(t0 + 120_000 + anti_spam.blackhole_conduta_strike3_ms)

  // 4ª recusa: blackhole sem repetir alerta admin.
  let #(_e4, d4) =
    anti_spam.registrar_recusa_conteudo(e3, id, id, None, t0 + 180_000)
  d4 |> should.equal(Silenciado(None))

  // limpar_inativos preserva registro dentro da janela de 24h.
  let e_limpo = anti_spam.limpar_inativos(e1, t0 + 3_700_000, 3_600_000)
  anti_spam.quantidade_chats(e_limpo) |> should.equal(1)

  // Após 24h a janela reinicia para 1º aviso seco.
  let #(_, d_depois) =
    anti_spam.registrar_recusa_conteudo(
      e1,
      id,
      id,
      None,
      t0 + anti_spam.janela_conduta_ms + 1000,
    )
  d_depois
  |> should.equal(AvisoLimite("Desculpe, não posso descrever este conteúdo.", 1))
}

pub fn admin_e_isento_de_strikes_de_conduta_test() {
  let admin = fixtures.id("tg:999")
  let #(_, d) =
    anti_spam.registrar_recusa_conteudo(
      novo_estado(),
      admin,
      admin,
      Some(admin),
      1000,
    )
  d |> should.equal(Permitido)
}

pub fn conduta_nao_polui_strikes_de_rate_limit_nem_acumula_a_cada_23h_test() {
  let id = fixtures.id("isolado@c.us")
  let t0 = 10_000_000
  let h23 = 23 * 3_600_000

  // 2 recusas em 24h dão pausa de 30m sem mexer no contador `strikes` de rate-limit.
  let #(e1, _) =
    anti_spam.registrar_recusa_conteudo(novo_estado(), id, id, None, t0)
  let #(e2, _) = anti_spam.registrar_recusa_conteudo(e1, id, id, None, t0 + h23)
  anti_spam.strikes_de(e2, id) |> should.equal(0)

  // 3ª recusa 23h depois da 2ª (46h após a 1ª): só há 2 recusas nos últimos 24h,
  // então NÃO pode escalar para blackhole de 24h.
  let #(_, d3) =
    anti_spam.registrar_recusa_conteudo(e2, id, id, None, t0 + 2 * h23)
  d3 |> should.equal(AvisoLimite(anti_spam.aviso_conduta_strike2, 2))
}

pub fn atrasada_com_peso_respeita_cota_de_videos_test() {
  let id = fixtures.id("atrasada_vid@c.us")
  let agora = anti_spam.dia_ms + 1000
  // 20 vídeos atrasados (peso 5.0 cada = 100.0 pontos) atingem o teto.
  let estado =
    list.fold(de_1_a(20), novo_estado(), fn(e, _) {
      anti_spam.avaliar_atrasada_com_peso(e, id, id, None, 5.0, agora).0
    })
  let #(e1, d1) =
    anti_spam.avaliar_atrasada_com_peso(estado, id, id, None, 5.0, agora)
  d1 |> should.equal(AvisoLimite(anti_spam.aviso_limite_diario, 1))
  anti_spam.avaliar_atrasada_com_peso(e1, id, id, None, 5.0, agora).1
  |> should.equal(Descartado)
}
