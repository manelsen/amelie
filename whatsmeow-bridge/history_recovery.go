package main

import (
	"log"
	"sort"
	"time"

	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

// Recuperação das mensagens enviadas enquanto a sessão estava fora do ar.
//
// Depois de um logout e novo pareamento, o WhatsApp não reentrega o que
// chegou sem aparelho vinculado: essas mensagens só aparecem no history sync.
// De cada conversa privada, a ponte reaproveita as mensagens do usuário
// posteriores à última resposta da Amélie. O que já foi respondido fica antes
// dessa resposta; o que a ponte já entregou é barrado pela deduplicação da
// webhook_queue e, no Gleam, pela de mensagens_recebidas.

// historyRecoveryMaxAge limita a janela de recuperação após downtime para
// evitar despejar dias inteiros de backlog de uma vez.
const historyRecoveryMaxAge = 6 * time.Hour

// historyRecoveryMaxMessages limita quantas mensagens pendentes são
// recuperadas por pacote de HistorySync (mantendo as mais recentes).
const historyRecoveryMaxMessages = 15

// historyRecoveryDelay espaça a entrega de mensagens recuperadas do HistorySync.
// Variável para testes poderem zerá-la.
var historyRecoveryDelay = 5 * time.Second

func (b *Bridge) handleConnectedChipCheck() {
	c := b.wa()
	if c == nil || c.Store == nil || c.Store.ID == nil {
		return
	}
	b.checkConnectedPhone(c.Store.ID.User)
}

func (b *Bridge) checkConnectedPhone(currentPhone string) {
	b.historyMu.Lock()
	b.historyRecovered = 0
	b.historyMu.Unlock()

	if b.queueDB == nil || currentPhone == "" {
		return
	}
	lastPhone := b.getMeta("last_connected_phone")
	if lastPhone != "" && !samePhoneNumber(lastPhone, currentPhone) {
		log.Printf(
			"[WhatsApp] Troca de chip detectada (%s -> %s): ignorando HistorySync e limpando fila pendente",
			maskID(lastPhone),
			maskID(currentPhone),
		)
		b.skipHistorySync.Store(true)
		if n, err := b.clearPendingWebhooks(); err == nil && n > 0 {
			log.Printf("[WhatsApp] %d webhook(s) pendente(s) do chip anterior descartado(s)", n)
		}
	} else {
		b.skipHistorySync.Store(false)
	}
	_ = b.setMeta("last_connected_phone", currentPhone)
}

func capRecentHistoryMessages(msgs []*events.Message, max int) []*events.Message {
	if max <= 0 || len(msgs) <= max {
		return msgs
	}
	return msgs[len(msgs)-max:]
}

// pendingHistoryMessages devolve, em ordem cronológica, as mensagens do
// usuário de uma conversa que vieram depois da última resposta da Amélie e
// estão dentro de historyRecoveryMaxAge.
func pendingHistoryMessages(msgs []*events.Message, now time.Time) []*events.Message {
	var lastReply time.Time
	for _, msg := range msgs {
		if msg.Info.IsFromMe && msg.Info.Timestamp.After(lastReply) {
			lastReply = msg.Info.Timestamp
		}
	}
	oldest := now.Add(-historyRecoveryMaxAge)

	var pending []*events.Message
	for _, msg := range msgs {
		ts := msg.Info.Timestamp
		if msg.Info.IsFromMe || msg.Message == nil || !ts.After(lastReply) || ts.Before(oldest) {
			continue
		}
		pending = append(pending, msg)
	}
	sort.SliceStable(pending, func(i, j int) bool {
		return pending[i].Info.Timestamp.Before(pending[j].Info.Timestamp)
	})
	return pending
}

func (b *Bridge) handleHistorySync(evt *events.HistorySync) {
	if b.skipHistorySync.Load() {
		log.Printf("[WhatsApp] History sync ignorado: sessão iniciada após troca de chip")
		return
	}
	c := b.wa()
	if evt.Data == nil || c == nil {
		return
	}

	now := time.Now()
	var pending []*events.Message
	for _, conv := range evt.Data.GetConversations() {
		chat, err := types.ParseJID(conv.GetID())
		if err != nil || chatPolicyFor(chat.Server) != chatAccept {
			continue
		}
		parsed := make([]*events.Message, 0, len(conv.GetMessages()))
		for _, historyMsg := range conv.GetMessages() {
			msg, err := c.ParseWebMessage(chat, historyMsg.GetMessage())
			if err != nil {
				continue
			}
			parsed = append(parsed, msg)
		}
		pending = append(pending, pendingHistoryMessages(parsed, now)...)
	}
	if len(pending) == 0 {
		return
	}
	sort.SliceStable(pending, func(i, j int) bool {
		return pending[i].Info.Timestamp.Before(pending[j].Info.Timestamp)
	})
	if len(pending) > historyRecoveryMaxMessages {
		log.Printf(
			"[WhatsApp] History sync limitado: mantendo %d mais recentes de %d pendentes",
			historyRecoveryMaxMessages,
			len(pending),
		)
		pending = capRecentHistoryMessages(pending, historyRecoveryMaxMessages)
	}

	log.Printf("[WhatsApp] History sync: %d mensagem(ns) sem resposta a recuperar", len(pending))
	// Fora do handler: o download de mídia não pode segurar as mensagens novas.
	go b.recoverHistoryMessages(pending)
}

// recoverHistoryMessages entrega as mensagens recuperadas uma a uma, com
// cadência entre cada mensagem para evitar rajadas de saída.
func (b *Bridge) recoverHistoryMessages(msgs []*events.Message) {
	b.historyMu.Lock()
	defer b.historyMu.Unlock()
	if b.historySeen == nil {
		b.historySeen = make(map[types.MessageID]struct{})
	}

	remaining := historyRecoveryMaxMessages - b.historyRecovered
	if remaining <= 0 {
		log.Printf("[WhatsApp] History sync ignorado: teto de %d mensagens por reconexão já atingido", historyRecoveryMaxMessages)
		return
	}
	if len(msgs) > remaining {
		msgs = capRecentHistoryMessages(msgs, remaining)
	}

	delivered := 0
	for _, msg := range msgs {
		if b.historyRecovered >= historyRecoveryMaxMessages {
			break
		}
		if _, seen := b.historySeen[msg.Info.ID]; seen {
			continue
		}
		if delivered > 0 && historyRecoveryDelay > 0 {
			time.Sleep(historyRecoveryDelay)
		}
		b.historySeen[msg.Info.ID] = struct{}{}
		b.processMessage(msg)
		b.historyRecovered++
		delivered++
	}
}
