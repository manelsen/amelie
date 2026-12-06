package main

import (
	"path/filepath"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

func historyMsg(id string, fromMe bool, ts time.Time) *events.Message {
	return &events.Message{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{IsFromMe: fromMe},
			ID:            types.MessageID(id),
			Timestamp:     ts,
		},
		Message: &waE2E.Message{Conversation: proto.String("oi")},
	}
}

func ids(msgs []*events.Message) []string {
	out := make([]string, 0, len(msgs))
	for _, msg := range msgs {
		out = append(out, string(msg.Info.ID))
	}
	return out
}

func TestPendingHistoryMessagesKeepsOnlyAfterLastReply(t *testing.T) {
	now := time.Date(2026, 10, 27, 20, 0, 0, 0, time.UTC)
	ago := func(m int) time.Time { return now.Add(-time.Duration(m) * time.Minute) }

	// Ordem do history sync não é garantida: mais nova primeiro aqui.
	msgs := []*events.Message{
		historyMsg("depois-2", false, ago(1)),
		historyMsg("depois-1", false, ago(5)),
		historyMsg("resposta", true, ago(10)),
		historyMsg("respondida", false, ago(11)),
	}

	got := ids(pendingHistoryMessages(msgs, now))
	want := []string{"depois-1", "depois-2"}
	if len(got) != len(want) || got[0] != want[0] || got[1] != want[1] {
		t.Fatalf("pendentes = %v, esperado %v", got, want)
	}
}

func TestPendingHistoryMessagesWithoutReplyTakesAllRecent(t *testing.T) {
	now := time.Date(2026, 10, 27, 20, 0, 0, 0, time.UTC)

	msgs := []*events.Message{
		historyMsg("antiga", false, now.Add(-historyRecoveryMaxAge-time.Minute)),
		historyMsg("recente", false, now.Add(-time.Hour)),
	}

	got := ids(pendingHistoryMessages(msgs, now))
	if len(got) != 1 || got[0] != "recente" {
		t.Fatalf("pendentes = %v, esperado [recente]", got)
	}
}

func TestPendingHistoryMessagesSkipsEmptyAndAnswered(t *testing.T) {
	now := time.Date(2026, 10, 27, 20, 0, 0, 0, time.UTC)
	vazia := historyMsg("vazia", false, now.Add(-time.Minute))
	vazia.Message = nil

	msgs := []*events.Message{
		historyMsg("respondida", false, now.Add(-3*time.Minute)),
		historyMsg("resposta", true, now.Add(-2*time.Minute)),
		vazia,
	}

	if got := pendingHistoryMessages(msgs, now); len(got) != 0 {
		t.Fatalf("pendentes = %v, esperado nenhuma", ids(got))
	}
}

func TestRecoverHistoryMessagesSkipsRepeated(t *testing.T) {
	bridge := &Bridge{}
	msg := historyMsg("repetida", false, time.Now())
	bridge.historySeen = map[types.MessageID]struct{}{msg.Info.ID: {}}

	// Já vista: não chega a processMessage, que precisaria de cliente e fila.
	bridge.recoverHistoryMessages([]*events.Message{msg})
}

func TestCapRecentHistoryMessagesKeepsNewest(t *testing.T) {
	now := time.Date(2026, 10, 27, 20, 0, 0, 0, time.UTC)
	msgs := make([]*events.Message, 0, 25)
	for i := 1; i <= 25; i++ {
		msgs = append(msgs, historyMsg(string(rune('A'+i-1)), false, now.Add(time.Duration(i)*time.Second)))
	}
	capped := capRecentHistoryMessages(msgs, historyRecoveryMaxMessages)
	if len(capped) != historyRecoveryMaxMessages {
		t.Fatalf("esperava %d msgs, obteve %d", historyRecoveryMaxMessages, len(capped))
	}
	if capped[0].Info.ID != msgs[10].Info.ID {
		t.Fatalf("esperava primeira mantida = %s, obteve %s", msgs[10].Info.ID, capped[0].Info.ID)
	}
}

func TestHandleHistorySyncSkipsWhenFlagged(t *testing.T) {
	bridge := &Bridge{}
	bridge.skipHistorySync.Store(true)
	// Não deve entrar em panic mesmo com cliente nil quando skipHistorySync está ativo.
	bridge.handleHistorySync(&events.HistorySync{})
}

func TestCheckConnectedPhoneResetsSkipOnSameChipReconnect(t *testing.T) {
	bridge := &Bridge{
		cfg: Config{DBPath: filepath.Join(t.TempDir(), "session.db")},
	}
	if err := bridge.initQueueDB(); err != nil {
		t.Fatalf("initQueueDB falhou: %v", err)
	}
	defer bridge.queueDB.Close()

	bridge.checkConnectedPhone("5511999990001")
	if bridge.skipHistorySync.Load() {
		t.Fatal("primeira conexão não deveria ativar skipHistorySync")
	}

	bridge.checkConnectedPhone("5511999990002")
	if !bridge.skipHistorySync.Load() {
		t.Fatal("troca de chip deveria ativar skipHistorySync")
	}

	bridge.checkConnectedPhone("5511999990002")
	if bridge.skipHistorySync.Load() {
		t.Fatal("reconexão no mesmo chip deveria resetar skipHistorySync")
	}
}

func TestRecoverHistoryMessagesCapsAcrossMultipleChunks(t *testing.T) {
	bridge := &Bridge{
		cfg: Config{DBPath: filepath.Join(t.TempDir(), "session.db")},
	}
	if err := bridge.initQueueDB(); err != nil {
		t.Fatalf("initQueueDB falhou: %v", err)
	}
	defer bridge.queueDB.Close()

	bridge.historyRecovered = historyRecoveryMaxMessages
	// Com o orçamento global esgotado, não chega a chamar processMessage (que falharia com cliente nil).
	bridge.recoverHistoryMessages([]*events.Message{historyMsg("excedente", false, time.Now())})
	if bridge.historyRecovered != historyRecoveryMaxMessages {
		t.Fatalf("esperava contador em %d, obteve %d", historyRecoveryMaxMessages, bridge.historyRecovered)
	}

	// Nova reconexão zera o orçamento global.
	bridge.checkConnectedPhone("5511999990001")
	if bridge.historyRecovered != 0 {
		t.Fatalf("esperava orçamento zerado após reconexão, obteve %d", bridge.historyRecovered)
	}
}
