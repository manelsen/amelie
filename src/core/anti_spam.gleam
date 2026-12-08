//// Lógica pura de rate limiting por token bucket e mitigação progressiva de spam.
//// Totalmente determinística: recebe estado e timestamps, retorna novo estado e decisão.

import core/recusa_conteudo
import dominio/id_chat.{type IdChat}
import dominio/mensagem.{type Conteudo}
import gleam/bool
import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

// ---------------------------------------------------------------------------
// Constantes de calibração
// ---------------------------------------------------------------------------

// O custo é limitado pelo teto diário. O balde só reparte a vez nas filas de
// mídia, que são compartilhadas entre todos os chats, e não deve atrapalhar o
// uso normal: um álbum de até 10 fotos ou uma conversa por áudio passam sem aviso.

/// Capacidade máxima do balde de tokens: cabe um álbum de 10 fotos.
pub const max_tokens: Float = 10.0

/// Taxa de recarga: 1 token a cada 6 segundos (10 por minuto).
pub const recarga_por_segundo: Float = 0.16666666666666666

/// Dívida máxima do balde com mídia adiada: 20 mídias além do álbum de 10,
/// a última processada cerca de 2 min depois. Passou disso, vale o strike.
pub const divida_maxima_tokens: Float = 20.0

/// Aviso enviado na primeira mídia adiada de uma rajada.
pub const aviso_midias_adiadas: String =
  "📥 Recebi muitas mídias de uma vez. Vou descrevendo uma por uma, no meu ritmo; pode levar alguns minutos."

/// Janela para detecção de rajada de flood de texto: 8 mensagens em até 5 s.
pub const janela_flood_ms: Int = 5000

/// Mensagens de texto dentro da janela que caracterizam flood automatizado.
/// Acima do ritmo de quem manda frases picadas ("oi", "tudo bem", "queria...").
pub const limite_msgs_flood: Int = 8

/// Cooldown do Strike 1: 30 segundos de pausa após esgotar tokens normais.
pub const cooldown_strike1_ms: Int = 30_000

/// Cooldown do Strike 2: 5 minutos de pausa após reincidência durante cooldown.
pub const cooldown_strike2_ms: Int = 300_000

/// Quarentena do Strike 3: 30 minutos de silenciamento total (blackhole).
pub const quarentena_strike3_ms: Int = 1_800_000

/// Carência após um aviso: mensagens que chegam nesse intervalo já estavam a
/// caminho (um álbum chega como várias mensagens em milissegundos) e o usuário
/// ainda não viu o aviso. São descartadas sem escalar o strike.
pub const carencia_reincidencia_ms: Int = 3000

/// Tempo de inatividade após o qual os strikes de um usuário são perdoados (10 min).
pub const perdao_strikes_inatividade_ms: Int = 600_000

/// Teto diário de pontos ponderados por chat (dia UTC).
/// Vídeo = 5.0, documento / texto longo (> 1500 chars) = 3.0, demais = 1.0.
pub const limite_diario_pontos: Float = 100.0

/// Equivalente em mensagens de peso 1.0 do teto diário.
pub const limite_diario_mensagens: Int = 100

/// Comprimento mínimo em caracteres para um texto contar como pesado (peso 3.0).
pub const limite_texto_longo_chars: Int = 1500

/// Duração de um dia em milissegundos, para o contador diário.
pub const dia_ms: Int = 86_400_000

/// Aviso enviado uma única vez quando o chat atinge o teto diário.
pub const aviso_limite_diario: String =
  "📅 Você atingiu o limite diário de mensagens da Amélie. O contador zera à meia-noite (UTC)."

/// Janela de acúmulo para strikes de conduta (recusa de conteúdo): 24 horas.
pub const janela_conduta_ms: Int = 86_400_000

/// Pausa no 2º strike de conduta dentro de 24h: 30 minutos.
pub const pausa_conduta_strike2_ms: Int = 1_800_000

/// Blackhole silencioso a partir do 3º strike de conduta dentro de 24h: 24 horas.
pub const blackhole_conduta_strike3_ms: Int = 86_400_000

/// Aviso enviado na 2ª recusa de conteúdo em 24h.
pub const aviso_conduta_strike2: String =
  "Desculpe, não posso processar este conteúdo. Por reincidência, este chat foi pausado por 30 minutos."

// ---------------------------------------------------------------------------
// Tipos de Domínio
// ---------------------------------------------------------------------------

pub type DecisaoAntiSpam {
  /// Mensagem aceita para processamento.
  Permitido
  /// Limite de taxa atingido. Deve responder ao usuário com o aviso explicativo.
  /// `nivel` é o strike que vai para o registro de incidentes (o teto diário
  /// conta como 1).
  AvisoLimite(motivo: String, nivel: Int)
  /// Mensagem que já estava a caminho quando o aviso saiu (carência). Descarta
  /// sem registrar incidente: não é reincidência.
  Descartado
  /// Mídia que passou do balde: processar depois de `espera_ms`, quando a
  /// recarga cobrir o custo, sem gastar outra verificação. `avisar` vem só
  /// na primeira mídia adiada de uma rajada, para um aviso único.
  Adiar(espera_ms: Int, avisar: Bool)
  /// Usuário em quarentena/jail. Deve descartar silenciosamente (blackhole).
  /// Se `Some(alerta)`, Amélie deve encaminhar o alerta ao administrador.
  Silenciado(notificar_admin: Option(String))
}

type RegistroChat {
  RegistroChat(
    tokens: Float,
    ultimo_ts_ms: Int,
    strikes: Int,
    quarentena_ate_ms: Int,
    recentes_ts: List(Int),
    /// Dia (agora_ms / dia_ms) a que `pontos_no_dia` se refere.
    dia: Int,
    /// Pontos ponderados acumulados nesse dia.
    pontos_no_dia: Float,
    /// Se o aviso único de teto diário já foi enviado nesse dia.
    avisado_limite_diario: Bool,
    /// Timestamps (ms) das recusas de conteúdo dentro da janela de 24h.
    recusas_ts: List(Int),
    /// Deadline (ms) de pausa/blackhole por conduta (independente de `strikes`).
    bloqueio_conduta_ate_ms: Int,
    /// Se o bloqueio de conduta atual é blackhole silencioso (3+ recusas em 24h).
    silenciado_conduta: Bool,
  )
}

/// Estado interno encapsulado do controle anti-spam por chat.
pub opaque type EstadoAntiSpam {
  EstadoAntiSpam(chats: Dict(IdChat, RegistroChat), banidos: List(String))
}

pub fn novo_estado() -> EstadoAntiSpam {
  EstadoAntiSpam(chats: dict.new(), banidos: [])
}

/// Inicializa o estado com banimentos permanentes já persistidos.
pub fn novo_estado_com_banidos(banidos: List(String)) -> EstadoAntiSpam {
  let limpos =
    list.fold(banidos, [], fn(acc, item) {
      let alvo = string.trim(item)
      case alvo == "" || list.any(acc, id_chat.alvos_equivalentes(_, alvo)) {
        True -> acc
        False -> [alvo, ..acc]
      }
    })
    |> list.reverse
  EstadoAntiSpam(chats: dict.new(), banidos: limpos)
}

/// Verifica se o chat ou remetente corresponde a algum banimento permanente.
pub fn esta_banido(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
) -> Bool {
  list.any(estado.banidos, fn(alvo) {
    id_chat.corresponde(chat_id, alvo) || id_chat.corresponde(remetente, alvo)
  })
}

/// Quantidade de chats rastreados atualmente em memória.
pub fn quantidade_chats(estado: EstadoAntiSpam) -> Int {
  dict.size(estado.chats)
}

/// Nível atual de strikes registrado para `chat_id` (0 se ausente).
pub fn strikes_de(estado: EstadoAntiSpam, chat_id: IdChat) -> Int {
  case dict.get(estado.chats, chat_id) {
    Ok(reg) -> reg.strikes
    Error(Nil) -> 0
  }
}

/// Timestamp em ms até quando `chat_id` está em quarentena/pausa (0 se livre).
pub fn quarentena_ate_ms(estado: EstadoAntiSpam, chat_id: IdChat) -> Int {
  case dict.get(estado.chats, chat_id) {
    Ok(reg) -> int.max(reg.quarentena_ate_ms, reg.bloqueio_conduta_ate_ms)
    Error(Nil) -> 0
  }
}

/// Saldo atual de tokens do balde para `chat_id` (ou `max_tokens` se ausente).
pub fn tokens_de(estado: EstadoAntiSpam, chat_id: IdChat) -> Float {
  case dict.get(estado.chats, chat_id) {
    Ok(reg) -> reg.tokens
    Error(Nil) -> max_tokens
  }
}

fn salvar_registro(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  reg: RegistroChat,
) -> EstadoAntiSpam {
  EstadoAntiSpam(..estado, chats: dict.insert(estado.chats, chat_id, reg))
}

// ---------------------------------------------------------------------------
// Cálculo de peso por tipo de mídia
// ---------------------------------------------------------------------------

/// Peso de cada mensagem no balde e na cota diária. Foto, áudio e texto curto
/// pesam 1.0; documento e texto longo (> 1500 chars) pesam 3.0; vídeo pesa 5.0.
pub fn peso_mensagem(corpo: Conteudo) -> Float {
  case corpo {
    mensagem.Video(..) -> 5.0
    mensagem.Documento(..) -> 3.0
    mensagem.Texto(texto) ->
      case string.length(texto) > limite_texto_longo_chars {
        True -> 3.0
        False -> 1.0
      }
    _ -> 1.0
  }
}

// ---------------------------------------------------------------------------
// Avaliação principal (Pura)
// ---------------------------------------------------------------------------

/// Avalia uma mensagem como texto: conta para o flood. Atalho de
/// `avaliar_carga` para quem só tem o peso.
pub fn avaliar(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  admin: Option(IdChat),
  peso: Float,
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  avaliar_carga(estado, chat_id, remetente, admin, peso, True, agora_ms)
}

/// Só texto conta para o flood: um álbum chega como uma rajada de mídia e já
/// é limitado pelo balde. Mídia indisponível também fica de fora: um álbum
/// cuja leitura falhou chega como uma rajada delas, sem culpa do usuário.
pub fn conta_para_flood(corpo: Conteudo) -> Bool {
  case corpo {
    mensagem.Texto(_) | mensagem.Comando(..) -> True
    _ -> False
  }
}

fn isento_admin(
  admin: Option(IdChat),
  chat_id: IdChat,
  remetente: IdChat,
) -> Bool {
  admin == Some(chat_id) || admin == Some(remetente)
}

fn obter_registro(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  agora_ms: Int,
) -> RegistroChat {
  case dict.get(estado.chats, chat_id) {
    Ok(r) -> r
    Error(_) ->
      RegistroChat(
        tokens: max_tokens,
        ultimo_ts_ms: agora_ms,
        strikes: 0,
        quarentena_ate_ms: 0,
        recentes_ts: [],
        dia: agora_ms / dia_ms,
        pontos_no_dia: 0.0,
        avisado_limite_diario: False,
        recusas_ts: [],
        bloqueio_conduta_ate_ms: 0,
        silenciado_conduta: False,
      )
  }
}

fn pontos_hoje(reg: RegistroChat, dia_atual: Int) -> Float {
  case reg.dia == dia_atual {
    True -> reg.pontos_no_dia
    False -> 0.0
  }
}

fn avisado_hoje(reg: RegistroChat, dia_atual: Int) -> Bool {
  case reg.dia == dia_atual {
    True -> reg.avisado_limite_diario
    False -> False
  }
}

fn formatar_alerta_quarentena(
  titulo: String,
  rodape: String,
  remetente: IdChat,
  chat_id: IdChat,
) -> String {
  "🚨 *[Anti-Spam] "
  <> titulo
  <> "*\n• Telefone: `"
  <> id_chat.formatar_legivel(remetente)
  <> "`\n• Chat: `"
  <> id_chat.para_texto(chat_id)
  <> "`\n• "
  <> rodape
}

pub fn avaliar_carga(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  admin: Option(IdChat),
  peso: Float,
  conta_flood: Bool,
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  use <- bool.guard(isento_admin(admin, chat_id, remetente), #(
    estado,
    Permitido,
  ))
  use <- bool.guard(esta_banido(estado, chat_id, remetente), #(
    estado,
    Silenciado(None),
  ))
  let reg = obter_registro(estado, chat_id, agora_ms)
  case agora_ms < reg.bloqueio_conduta_ate_ms {
    True -> {
      let decisao = case reg.silenciado_conduta {
        True -> Silenciado(None)
        False -> Descartado
      }
      #(salvar_registro(estado, chat_id, tocar(reg, agora_ms)), decisao)
    }
    False ->
      case agora_ms < reg.quarentena_ate_ms {
        True -> avaliar_em_quarentena(estado, chat_id, remetente, reg, agora_ms)
        False ->
          avaliar_livre(
            estado,
            chat_id,
            remetente,
            reg,
            peso,
            conta_flood,
            agora_ms,
          )
      }
  }
}

/// Avaliação de mensagem atrasada com peso padrão `1.0`.
pub fn avaliar_atrasada(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  admin: Option(IdChat),
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  avaliar_atrasada_com_peso(estado, chat_id, remetente, admin, 1.0, agora_ms)
}

/// Avaliação de mensagem atrasada respeitando o peso real da mídia na cota diária.
pub fn avaliar_atrasada_com_peso(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  admin: Option(IdChat),
  peso: Float,
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  use <- bool.guard(isento_admin(admin, chat_id, remetente), #(
    estado,
    Permitido,
  ))
  use <- bool.guard(esta_banido(estado, chat_id, remetente), #(
    estado,
    Silenciado(None),
  ))
  let dia_atual = agora_ms / dia_ms
  case dict.get(estado.chats, chat_id) {
    Ok(reg)
      if { agora_ms < reg.quarentena_ate_ms && reg.strikes >= 3 }
      || { agora_ms < reg.bloqueio_conduta_ate_ms && reg.silenciado_conduta }
    -> #(estado, Silenciado(None))
    _ -> {
      let reg = obter_registro(estado, chat_id, agora_ms)
      let pontos = pontos_hoje(reg, dia_atual)
      let avisado = avisado_hoje(reg, dia_atual)
      let #(decisao, novos_pontos, novo_avisado) = case
        pontos <. limite_diario_pontos,
        avisado
      {
        True, _ -> #(Permitido, pontos +. peso, False)
        False, False -> #(AvisoLimite(aviso_limite_diario, 1), pontos, True)
        // Acima do teto o usuário já foi avisado e não fez nada de errado:
        // descarte simples, sem virar incidente de quarentena.
        False, True -> #(Descartado, pontos, True)
      }
      let novo_reg =
        RegistroChat(
          ..reg,
          dia: dia_atual,
          pontos_no_dia: novos_pontos,
          avisado_limite_diario: novo_avisado,
        )
      #(salvar_registro(estado, chat_id, novo_reg), decisao)
    }
  }
}

/// Tempo até a recarga zerar a dívida `restante` (negativo), arredondado
/// para cima.
fn espera_para_saldar(restante: Float) -> Int {
  float.ceiling(float.negate(restante) /. recarga_por_segundo *. 1000.0)
  |> float.round
}

/// Tokens do balde depois da recarga desde `ultimo_ts_ms`.
fn recarregar(reg: RegistroChat, agora_ms: Int) -> Float {
  let delta_s =
    float.max(0.0, int.to_float(agora_ms - reg.ultimo_ts_ms) /. 1000.0)
  float.min(max_tokens, reg.tokens +. delta_s *. recarga_por_segundo)
}

/// Avança `ultimo_ts_ms` (que conta para o perdão de strikes) sem perder a
/// recarga do intervalo: senão quem insiste durante a pausa sai dela com o
/// balde vazio e volta direto para a quarentena.
fn tocar(reg: RegistroChat, agora_ms: Int) -> RegistroChat {
  RegistroChat(..reg, tokens: recarregar(reg, agora_ms), ultimo_ts_ms: agora_ms)
}

fn avaliar_em_quarentena(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  reg: RegistroChat,
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  let inicio_pausa = case reg.strikes {
    1 -> reg.quarentena_ate_ms - cooldown_strike1_ms
    _ -> reg.quarentena_ate_ms - cooldown_strike2_ms
  }
  let em_carencia =
    reg.strikes < 3 && agora_ms - inicio_pausa < carencia_reincidencia_ms
  use <- bool.guard(em_carencia, #(
    salvar_registro(estado, chat_id, tocar(reg, agora_ms)),
    Descartado,
  ))
  case reg.strikes >= 3 {
    // Já está no Strike 3 (Quarentena/Blackhole): descarte silencioso sem notificar de novo.
    True -> {
      #(
        salvar_registro(estado, chat_id, tocar(reg, agora_ms)),
        Silenciado(None),
      )
    }
    // Reincidência durante Strike 2 (timeout de 5 min) -> escala para Strike 3 (Jail 30m)
    False ->
      case reg.strikes == 2 {
        True -> {
          let alerta =
            formatar_alerta_quarentena(
              "Chat silenciado por 30m por reincidência durante timeout",
              "Ação: Quarentena ativada.",
              remetente,
              chat_id,
            )
          let novo_reg =
            RegistroChat(
              ..tocar(reg, agora_ms),
              strikes: 3,
              quarentena_ate_ms: agora_ms + quarentena_strike3_ms,
            )
          #(
            salvar_registro(estado, chat_id, novo_reg),
            Silenciado(Some(alerta)),
          )
        }
        // Reincidência durante Strike 1 (cooldown de 30s) -> escala para Strike 2 (Timeout 5m)
        False -> {
          let aviso =
            "⚠️ Muitas mensagens durante o tempo de espera. Seu chat foi pausado por 5 minutos."
          let novo_reg =
            RegistroChat(
              ..tocar(reg, agora_ms),
              strikes: 2,
              quarentena_ate_ms: agora_ms + cooldown_strike2_ms,
            )
          #(salvar_registro(estado, chat_id, novo_reg), AvisoLimite(aviso, 2))
        }
      }
  }
}

fn avaliar_livre(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  reg: RegistroChat,
  peso: Float,
  conta_flood: Bool,
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  // Perdão de strikes após período longo de bom comportamento
  let strikes_atuais = case
    agora_ms - reg.ultimo_ts_ms > perdao_strikes_inatividade_ms
  {
    True -> 0
    False -> reg.strikes
  }

  // 3. Detecção de rajada de flood volumétrico (8 textos em 5 s)
  let recentes_filtrados =
    list.filter(reg.recentes_ts, fn(ts) { agora_ms - ts <= janela_flood_ms })
  let novos_recentes = case conta_flood {
    True -> [agora_ms, ..recentes_filtrados]
    False -> recentes_filtrados
  }

  case list.length(novos_recentes) >= limite_msgs_flood {
    True -> {
      // Disparo imediato de flood automatizado -> pula direto para Strike 3
      let alerta =
        formatar_alerta_quarentena(
          "Chat silenciado por 30m por flood volumétrico",
          "Motivo: 8 ou mais mensagens de texto em 5 segundos.",
          remetente,
          chat_id,
        )
      let novo_reg =
        RegistroChat(
          tokens: 0.0,
          ultimo_ts_ms: agora_ms,
          strikes: 3,
          quarentena_ate_ms: agora_ms + quarentena_strike3_ms,
          recentes_ts: novos_recentes,
          dia: reg.dia,
          pontos_no_dia: reg.pontos_no_dia,
          avisado_limite_diario: reg.avisado_limite_diario,
          recusas_ts: reg.recusas_ts,
          bloqueio_conduta_ate_ms: reg.bloqueio_conduta_ate_ms,
          silenciado_conduta: reg.silenciado_conduta,
        )
      #(salvar_registro(estado, chat_id, novo_reg), Silenciado(Some(alerta)))
    }

    False -> {
      // 4. Token Bucket convencional
      let tokens_recarregados = recarregar(reg, agora_ms)
      let restante = tokens_recarregados -. peso
      // Mídia que passa do balde fica adiada em vez de descartada, enquanto a
      // dívida couber; texto (o que conta para flood) segue a regra de sempre.
      let adiavel = !conta_flood && restante >=. 0.0 -. divida_maxima_tokens
      let dia_atual = agora_ms / dia_ms
      let pontos = pontos_hoje(reg, dia_atual)
      let avisado = avisado_hoje(reg, dia_atual)
      // No teto, o aviso do teto (e depois o descarte) vale mesmo com o balde
      // vazio: passar do limite do dia não é motivo de strike.
      let no_teto = pontos >=. limite_diario_pontos

      case restante >=. 0.0 || adiavel || no_teto {
        True -> {
          let #(decisao, novos_pontos, novo_avisado) = case
            no_teto,
            avisado,
            restante >=. 0.0
          {
            False, _, True -> #(Permitido, pontos +. peso, False)
            False, _, False -> #(
              Adiar(
                espera_ms: espera_para_saldar(restante),
                avisar: tokens_recarregados >=. 0.0,
              ),
              pontos +. peso,
              False,
            )
            True, False, _ -> #(
              AvisoLimite(aviso_limite_diario, 1),
              pontos,
              True,
            )
            // Acima do teto o usuário já foi avisado e não fez nada de
            // errado: descarte simples, sem virar incidente de quarentena.
            True, True, _ -> #(Descartado, pontos, True)
          }
          // Acima do teto não consome token nem soma strike: só descarta.
          let tokens_restantes = case decisao {
            Permitido | Adiar(..) -> restante
            _ -> tokens_recarregados
          }
          let novo_reg =
            RegistroChat(
              tokens: tokens_restantes,
              ultimo_ts_ms: agora_ms,
              strikes: strikes_atuais,
              quarentena_ate_ms: 0,
              recentes_ts: novos_recentes,
              dia: dia_atual,
              pontos_no_dia: novos_pontos,
              avisado_limite_diario: novo_avisado,
              recusas_ts: reg.recusas_ts,
              bloqueio_conduta_ate_ms: reg.bloqueio_conduta_ate_ms,
              silenciado_conduta: reg.silenciado_conduta,
            )
          #(salvar_registro(estado, chat_id, novo_reg), decisao)
        }

        False -> {
          // Esgotou tokens: o strike sobe e a pausa segue o novo nível, para
          // quem já reincidiu não voltar à pausa leve de 30 s.
          let novo_strike = int.max(1, strikes_atuais + 1)
          let base =
            RegistroChat(
              tokens: 0.0,
              ultimo_ts_ms: agora_ms,
              strikes: novo_strike,
              quarentena_ate_ms: 0,
              recentes_ts: novos_recentes,
              dia: reg.dia,
              pontos_no_dia: reg.pontos_no_dia,
              avisado_limite_diario: reg.avisado_limite_diario,
              recusas_ts: reg.recusas_ts,
              bloqueio_conduta_ate_ms: reg.bloqueio_conduta_ate_ms,
              silenciado_conduta: reg.silenciado_conduta,
            )
          let #(novo_reg, decisao) = case novo_strike {
            1 -> {
              let aviso = case peso >=. 3.0 {
                True ->
                  "⏳ Calma lá! Mídias pesadas demandam mais tempo para processar. Por favor, aguarde 30 segundos antes de enviar outra."
                False ->
                  "⏳ Calma lá! Muitas mensagens seguidas. Por favor, aguarde 30 segundos antes de enviar outra."
              }
              #(
                RegistroChat(
                  ..base,
                  quarentena_ate_ms: agora_ms + cooldown_strike1_ms,
                ),
                AvisoLimite(aviso, 1),
              )
            }
            2 -> #(
              RegistroChat(
                ..base,
                quarentena_ate_ms: agora_ms + cooldown_strike2_ms,
              ),
              AvisoLimite(
                "⚠️ Muitas mensagens seguidas de novo. Seu chat foi pausado por 5 minutos.",
                2,
              ),
            )
            _ -> #(
              RegistroChat(
                ..base,
                strikes: 3,
                quarentena_ate_ms: agora_ms + quarentena_strike3_ms,
              ),
              Silenciado(
                Some(formatar_alerta_quarentena(
                  "Chat silenciado por 30m por reincidência",
                  "Ação: Quarentena ativada.",
                  remetente,
                  chat_id,
                )),
              ),
            )
          }
          #(salvar_registro(estado, chat_id, novo_reg), decisao)
        }
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Comandos e Gestão de Estado
// ---------------------------------------------------------------------------

/// Adiciona um banimento permanente em memória (blackhole silencioso).
/// Recusa alvo vazio ou tentativa de banir o próprio administrador.
/// Retorna `Ok(#(novo_estado, True))` se inseriu, `Ok(#(estado, False))` se já estava banido.
pub fn banir(
  estado: EstadoAntiSpam,
  alvo: String,
  admin: Option(IdChat),
) -> Result(#(EstadoAntiSpam, Bool), String) {
  let alvo = string.trim(alvo)
  use <- bool.guard(alvo == "", Error("Informe um chat_id ou telefone válido."))
  let alvo_eh_admin = case admin {
    Some(admin_id) -> id_chat.corresponde(admin_id, alvo)
    None -> False
  }
  use <- bool.guard(
    alvo_eh_admin,
    Error("Não é possível banir o administrador."),
  )
  case list.any(estado.banidos, id_chat.alvos_equivalentes(_, alvo)) {
    True -> Ok(#(estado, False))
    False ->
      Ok(#(EstadoAntiSpam(..estado, banidos: [alvo, ..estado.banidos]), True))
  }
}

/// Quantidade de chats banidos permanentemente.
pub fn contar_banidos(estado: EstadoAntiSpam) -> Int {
  list.length(estado.banidos)
}

/// Libera todo chat que `alvo` identifica: quarentena temporária e banimento permanente.
pub fn desbloquear(
  estado: EstadoAntiSpam,
  alvo: String,
) -> #(EstadoAntiSpam, Bool) {
  let chats_restantes =
    dict.filter(estado.chats, fn(chat_id, _) {
      !id_chat.corresponde(chat_id, alvo)
    })
  let banidos_restantes =
    list.filter(estado.banidos, fn(salvo) {
      !id_chat.alvos_equivalentes(salvo, alvo)
    })
  let mudou =
    dict.size(chats_restantes) < dict.size(estado.chats)
    || list.length(banidos_restantes) < list.length(estado.banidos)
  #(EstadoAntiSpam(chats: chats_restantes, banidos: banidos_restantes), mudou)
}

/// Consulta, sem gastar tokens, se a próxima mensagem do chat cairia na
/// quarentena ou banimento permanente. Serve para não baixar mídia que vai ser descartada.
pub fn em_quarentena(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  atrasada: Bool,
  agora_ms: Int,
) -> Bool {
  use <- bool.guard(
    list.any(estado.banidos, id_chat.corresponde(chat_id, _)),
    True,
  )
  case dict.get(estado.chats, chat_id) {
    Ok(reg) -> {
      let em_rate_limit =
        agora_ms < reg.quarentena_ate_ms && { !atrasada || reg.strikes >= 3 }
      let em_conduta =
        agora_ms < reg.bloqueio_conduta_ate_ms
        && { !atrasada || reg.silenciado_conduta }
      em_rate_limit || em_conduta
    }
    Error(Nil) -> False
  }
}

pub fn contar_silenciados(estado: EstadoAntiSpam, agora_ms: Int) -> Int {
  dict.fold(estado.chats, 0, fn(acc, _chat_id, reg) {
    let silenciado_rate = agora_ms < reg.quarentena_ate_ms && reg.strikes >= 3
    let silenciado_cond =
      agora_ms < reg.bloqueio_conduta_ate_ms && reg.silenciado_conduta
    case silenciado_rate || silenciado_cond {
      True -> acc + 1
      False -> acc
    }
  })
}

/// Registra uma recusa de conteúdo (`ErroConteudoRecusado`) com janela real de
/// 24h por timestamps, isolada do contador `strikes` de rate-limit:
/// 1ª aviso seco, 2ª pausa de 30m, 3ª+ blackhole silencioso de 24h + alerta admin.
pub fn registrar_recusa_conteudo(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  admin: Option(IdChat),
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  use <- bool.guard(isento_admin(admin, chat_id, remetente), #(
    estado,
    Permitido,
  ))
  use <- bool.guard(esta_banido(estado, chat_id, remetente), #(
    estado,
    Silenciado(None),
  ))
  let reg = obter_registro(estado, chat_id, agora_ms)
  let recentes =
    list.filter(reg.recusas_ts, fn(ts) { agora_ms - ts <= janela_conduta_ms })
  let novas_recusas = [agora_ms, ..recentes]
  let total = list.length(novas_recusas)
  let base = RegistroChat(..reg, recusas_ts: novas_recusas)
  let #(novo_reg, decisao) = case total {
    1 -> #(base, AvisoLimite(recusa_conteudo.mensagem_usuario, 1))
    2 -> #(
      RegistroChat(
        ..base,
        bloqueio_conduta_ate_ms: int.max(
          reg.bloqueio_conduta_ate_ms,
          agora_ms + pausa_conduta_strike2_ms,
        ),
      ),
      AvisoLimite(aviso_conduta_strike2, 2),
    )
    3 -> {
      let alerta =
        formatar_alerta_quarentena(
          "Chat silenciado por 24h por reincidência em conteúdo recusado",
          "Ação: Blackhole de 24h ativado (3 recusas em 24h).",
          remetente,
          chat_id,
        )
      #(
        RegistroChat(
          ..base,
          bloqueio_conduta_ate_ms: int.max(
            reg.bloqueio_conduta_ate_ms,
            agora_ms + blackhole_conduta_strike3_ms,
          ),
          silenciado_conduta: True,
        ),
        Silenciado(Some(alerta)),
      )
    }
    _ -> #(
      RegistroChat(
        ..base,
        bloqueio_conduta_ate_ms: int.max(
          reg.bloqueio_conduta_ate_ms,
          agora_ms + blackhole_conduta_strike3_ms,
        ),
        silenciado_conduta: True,
      ),
      Silenciado(None),
    )
  }
  #(salvar_registro(estado, chat_id, novo_reg), decisao)
}

pub fn limpar_inativos(
  estado: EstadoAntiSpam,
  agora_ms: Int,
  ttl_inatividade_ms: Int,
) -> EstadoAntiSpam {
  let hoje = agora_ms / dia_ms
  // Registro com contagem de hoje ou recusa de conduta na janela de 24h fica.
  EstadoAntiSpam(
    ..estado,
    chats: dict.filter(estado.chats, fn(_k, reg) {
      agora_ms < reg.quarentena_ate_ms
      || agora_ms < reg.bloqueio_conduta_ate_ms
      || agora_ms - reg.ultimo_ts_ms < ttl_inatividade_ms
      || { reg.dia == hoje && reg.pontos_no_dia >. 0.0 }
      || list.any(reg.recusas_ts, fn(ts) { agora_ms - ts <= janela_conduta_ms })
    }),
  )
}

// ---------------------------------------------------------------------------
// Extração e normalização de telefone de origem
// ---------------------------------------------------------------------------

/// Identificação legível de quem enviou: o remetente, não o chat.
pub fn extrair_telefone(remetente: IdChat) -> String {
  id_chat.formatar_legivel(remetente)
}

pub fn formatar_identificador(id: IdChat) -> String {
  id_chat.formatar_legivel(id)
}

pub fn formatar_numero_telefone(numero: String) -> String {
  id_chat.formatar_numero_telefone(numero)
}
