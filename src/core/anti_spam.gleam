// core/anti_spam.gleam
// Lógica pura de rate limiting por token bucket e mitigação progressiva de spam.
// Totalmente determinística: recebe estado e timestamps, retorna novo estado e decisão.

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

/// Teto diário de mensagens aceitas por chat (dia UTC). O token bucket sozinho
/// permite ~7.200 chamadas de IA por dia por número; o custo é do dono do bot.
pub const limite_diario_mensagens: Int = 300

/// Duração de um dia em milissegundos, para o contador diário.
pub const dia_ms: Int = 86_400_000

/// Aviso enviado uma única vez quando o chat atinge o teto diário.
pub const aviso_limite_diario: String =
  "📅 Você atingiu o limite diário de mensagens da Amélie. O contador zera à meia-noite (UTC)."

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

pub type RegistroChat {
  RegistroChat(
    tokens: Float,
    ultimo_ts_ms: Int,
    strikes: Int,
    quarentena_ate_ms: Int,
    recentes_ts: List(Int),
    /// Dia (agora_ms / dia_ms) a que `mensagens_no_dia` se refere.
    dia: Int,
    /// Mensagens aceitas nesse dia.
    mensagens_no_dia: Int,
  )
}

pub type EstadoAntiSpam =
  Dict(IdChat, RegistroChat)

pub fn novo_estado() -> EstadoAntiSpam {
  dict.new()
}

// ---------------------------------------------------------------------------
// Cálculo de peso por tipo de mídia
// ---------------------------------------------------------------------------

/// Peso de cada mensagem no balde. Foto e áudio são o uso principal (para quem
/// é cego, a nota de voz é o "texto") e pesam como texto; documento e vídeo
/// ocupam a fila por mais tempo.
pub fn peso_mensagem(corpo: Conteudo) -> Float {
  case corpo {
    mensagem.Video(..) -> 3.0
    mensagem.Documento(..) -> 2.0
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

pub fn avaliar_carga(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  admin: Option(IdChat),
  peso: Float,
  conta_flood: Bool,
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  // 1. Isenção total para o administrador do bot
  let eh_admin = admin == Some(chat_id) || admin == Some(remetente)

  case eh_admin {
    True -> #(estado, Permitido)
    False -> {
      let reg = case dict.get(estado, chat_id) {
        Ok(r) -> r
        Error(_) ->
          RegistroChat(
            tokens: max_tokens,
            ultimo_ts_ms: agora_ms,
            strikes: 0,
            quarentena_ate_ms: 0,
            recentes_ts: [],
            dia: agora_ms / dia_ms,
            mensagens_no_dia: 0,
          )
      }

      // 2. Verificar se o chat está sob cooldown/quarentena ativa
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
}

/// Avaliação de mensagem atrasada: enviada enquanto a Amélie estava fora do
/// ar e entregue agora, em lote. O ritmo de chegada não é do usuário, então
/// não passa pelo token bucket nem pela detecção de flood e não gera strike.
/// Continuam valendo a quarentena de quem já está silenciado e o teto diário.
pub fn avaliar_atrasada(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  remetente: IdChat,
  admin: Option(IdChat),
  agora_ms: Int,
) -> #(EstadoAntiSpam, DecisaoAntiSpam) {
  let eh_admin = admin == Some(chat_id) || admin == Some(remetente)
  let dia_atual = agora_ms / dia_ms

  case eh_admin, dict.get(estado, chat_id) {
    True, _ -> #(estado, Permitido)
    False, Ok(reg) if agora_ms < reg.quarentena_ate_ms && reg.strikes >= 3 -> #(
      estado,
      Silenciado(None),
    )
    False, registro -> {
      let reg = case registro {
        Ok(r) -> r
        Error(_) ->
          RegistroChat(
            tokens: max_tokens,
            ultimo_ts_ms: agora_ms,
            strikes: 0,
            quarentena_ate_ms: 0,
            recentes_ts: [],
            dia: dia_atual,
            mensagens_no_dia: 0,
          )
      }
      let contagem = case reg.dia == dia_atual {
        True -> reg.mensagens_no_dia
        False -> 0
      }
      let decisao = case contagem {
        c if c < limite_diario_mensagens -> Permitido
        c if c == limite_diario_mensagens -> AvisoLimite(aviso_limite_diario, 1)
        // Acima do teto o usuário já foi avisado e não fez nada de errado:
        // descarte simples, sem virar incidente de quarentena.
        _ -> Descartado
      }
      let novo_reg =
        RegistroChat(
          ..reg,
          dia: dia_atual,
          mensagens_no_dia: int.min(contagem + 1, limite_diario_mensagens + 1),
        )
      #(dict.insert(estado, chat_id, novo_reg), decisao)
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
    dict.insert(estado, chat_id, tocar(reg, agora_ms)),
    Descartado,
  ))
  case reg.strikes >= 3 {
    // Já está no Strike 3 (Quarentena/Blackhole): descarte silencioso sem notificar de novo.
    True -> {
      #(dict.insert(estado, chat_id, tocar(reg, agora_ms)), Silenciado(None))
    }
    // Reincidência durante Strike 2 (timeout de 5 min) -> escala para Strike 3 (Jail 30m)
    False ->
      case reg.strikes == 2 {
        True -> {
          let tel = extrair_telefone(remetente)
          let alerta =
            "🚨 *[Anti-Spam] Chat silenciado por 30m por reincidência durante timeout*\n"
            <> "• Telefone: `"
            <> tel
            <> "`\n"
            <> "• Chat: `"
            <> id_chat.para_texto(chat_id)
            <> "`\n"
            <> "• Ação: Quarentena ativada."
          let novo_reg =
            RegistroChat(
              ..tocar(reg, agora_ms),
              strikes: 3,
              quarentena_ate_ms: agora_ms + quarentena_strike3_ms,
            )
          #(dict.insert(estado, chat_id, novo_reg), Silenciado(Some(alerta)))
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
          #(dict.insert(estado, chat_id, novo_reg), AvisoLimite(aviso, 2))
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
      let tel = extrair_telefone(remetente)
      let alerta =
        "🚨 *[Anti-Spam] Chat silenciado por 30m por flood volumétrico*\n"
        <> "• Telefone: `"
        <> tel
        <> "`\n"
        <> "• Chat: `"
        <> id_chat.para_texto(chat_id)
        <> "`\n"
        <> "• Motivo: 8 ou mais mensagens de texto em 5 segundos."
      let novo_reg =
        RegistroChat(
          tokens: 0.0,
          ultimo_ts_ms: agora_ms,
          strikes: 3,
          quarentena_ate_ms: agora_ms + quarentena_strike3_ms,
          recentes_ts: novos_recentes,
          dia: reg.dia,
          mensagens_no_dia: reg.mensagens_no_dia,
        )
      #(dict.insert(estado, chat_id, novo_reg), Silenciado(Some(alerta)))
    }

    False -> {
      // 4. Token Bucket convencional
      let tokens_recarregados = recarregar(reg, agora_ms)
      let restante = tokens_recarregados -. peso
      // Mídia que passa do balde fica adiada em vez de descartada, enquanto a
      // dívida couber; texto (o que conta para flood) segue a regra de sempre.
      let adiavel = !conta_flood && restante >=. 0.0 -. divida_maxima_tokens
      let dia_atual = agora_ms / dia_ms
      let contagem = case reg.dia == dia_atual {
        True -> reg.mensagens_no_dia
        False -> 0
      }
      // No teto, o aviso do teto (e depois o descarte) vale mesmo com o balde
      // vazio: passar do limite do dia não é motivo de strike.
      let no_teto = contagem >= limite_diario_mensagens

      case restante >=. 0.0 || adiavel || no_teto {
        True -> {
          let decisao = case contagem {
            c if c < limite_diario_mensagens && restante >=. 0.0 -> Permitido
            c if c < limite_diario_mensagens ->
              Adiar(
                espera_ms: espera_para_saldar(restante),
                avisar: tokens_recarregados >=. 0.0,
              )
            c if c == limite_diario_mensagens ->
              AvisoLimite(aviso_limite_diario, 1)
            // Acima do teto o usuário já foi avisado e não fez nada de
            // errado: descarte simples, sem virar incidente de quarentena.
            _ -> Descartado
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
              mensagens_no_dia: int.min(
                contagem + 1,
                limite_diario_mensagens + 1,
              ),
            )
          #(dict.insert(estado, chat_id, novo_reg), decisao)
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
              mensagens_no_dia: reg.mensagens_no_dia,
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
              Silenciado(Some(
                "🚨 *[Anti-Spam] Chat silenciado por 30m por reincidência*\n"
                <> "• Telefone: `"
                <> extrair_telefone(remetente)
                <> "`\n"
                <> "• Chat: `"
                <> id_chat.para_texto(chat_id)
                <> "`\n"
                <> "• Ação: Quarentena ativada.",
              )),
            )
          }
          #(dict.insert(estado, chat_id, novo_reg), decisao)
        }
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Comandos e Gestão de Estado
// ---------------------------------------------------------------------------

/// Libera todo chat que `alvo` identifica: o ID completo ou só o número.
pub fn desbloquear(
  estado: EstadoAntiSpam,
  alvo: String,
) -> #(EstadoAntiSpam, Bool) {
  let restante =
    dict.filter(estado, fn(chat_id, _) { !id_chat.corresponde(chat_id, alvo) })
  #(restante, dict.size(restante) < dict.size(estado))
}

/// Consulta, sem gastar tokens, se a próxima mensagem do chat cairia na
/// quarentena. Serve para não baixar mídia que vai ser descartada. Para
/// mensagem atrasada só vale a quarentena do strike 3, como em
/// `avaliar_atrasada`.
pub fn em_quarentena(
  estado: EstadoAntiSpam,
  chat_id: IdChat,
  atrasada: Bool,
  agora_ms: Int,
) -> Bool {
  case dict.get(estado, chat_id) {
    Ok(reg) ->
      agora_ms < reg.quarentena_ate_ms && { !atrasada || reg.strikes >= 3 }
    Error(Nil) -> False
  }
}

pub fn contar_silenciados(estado: EstadoAntiSpam, agora_ms: Int) -> Int {
  dict.fold(estado, 0, fn(acc, _chat_id, reg) {
    case agora_ms < reg.quarentena_ate_ms && reg.strikes >= 3 {
      True -> acc + 1
      False -> acc
    }
  })
}

pub fn limpar_inativos(
  estado: EstadoAntiSpam,
  agora_ms: Int,
  ttl_inatividade_ms: Int,
) -> EstadoAntiSpam {
  let hoje = agora_ms / dia_ms
  // Registro com contagem de hoje fica, senão uma pausa curta zeraria o teto.
  dict.filter(estado, fn(_k, reg) {
    agora_ms < reg.quarentena_ate_ms
    || agora_ms - reg.ultimo_ts_ms < ttl_inatividade_ms
    || { reg.dia == hoje && reg.mensagens_no_dia > 0 }
  })
}

// ---------------------------------------------------------------------------
// Extração e normalização de telefone de origem
// ---------------------------------------------------------------------------

/// Identificação legível de quem enviou: o remetente, não o chat.
pub fn extrair_telefone(remetente: IdChat) -> String {
  formatar_identificador(remetente)
}

pub fn formatar_identificador(id: IdChat) -> String {
  case id_chat.numero_telegram(id) {
    Ok(numero) -> "Telegram: " <> int.to_string(numero)
    Error(Nil) -> {
      let jid = id_chat.para_texto(id)
      let #(usuario_com_dev, servidor) = case string.split_once(jid, "@") {
        Ok(#(u, s)) -> #(u, s)
        Error(_) -> #(jid, "")
      }
      let usuario = case string.split_once(usuario_com_dev, ":") {
        Ok(#(u, _dev)) -> u
        Error(_) -> usuario_com_dev
      }

      case servidor {
        "lid" -> "LID: " <> usuario
        "g.us" -> "Grupo: " <> usuario
        _ -> formatar_numero_telefone(usuario)
      }
    }
  }
}

pub fn formatar_numero_telefone(numero: String) -> String {
  let digitos =
    numero
    |> string.to_graphemes()
    |> list.filter(fn(g) { string.contains("0123456789", g) })
    |> string.join("")

  let len = string.length(digitos)
  case string.starts_with(digitos, "55") {
    True -> {
      case len {
        // Celular padrão: 55 + DDD (2) + 9 dígitos = 13 dígitos
        13 -> {
          let ddd = string.slice(digitos, 2, 2)
          let parte1 = string.slice(digitos, 4, 5)
          let parte2 = string.slice(digitos, 9, 4)
          "+55 (" <> ddd <> ") " <> parte1 <> "-" <> parte2
        }
        // Fixo ou antigo: 55 + DDD (2) + 8 dígitos = 12 dígitos
        12 -> {
          let ddd = string.slice(digitos, 2, 2)
          let parte1 = string.slice(digitos, 4, 4)
          let parte2 = string.slice(digitos, 8, 4)
          "+55 (" <> ddd <> ") " <> parte1 <> "-" <> parte2
        }
        _ -> "+" <> digitos
      }
    }
    False ->
      case len > 0 {
        True -> "+" <> digitos
        False -> numero
      }
  }
}
