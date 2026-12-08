package main

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/proto/waCompanionReg"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/types"
)

func TestOutboundPacerEnforcesMinGapAfterCompletion(t *testing.T) {
	p := newOutboundPacer(40*time.Millisecond, 10*time.Millisecond, 0)
	var firstEnd, secondStart time.Time
	var mu sync.Mutex
	calls := 0

	start := time.Now()
	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			err := p.run(context.Background(), func() error {
				mu.Lock()
				calls++
				n := calls
				if n == 2 {
					secondStart = time.Now()
				}
				mu.Unlock()
				time.Sleep(35 * time.Millisecond)
				if n == 1 {
					mu.Lock()
					firstEnd = time.Now()
					mu.Unlock()
				}
				return nil
			})
			if err != nil {
				t.Errorf("pacer.run falhou: %v", err)
			}
		}()
	}
	wg.Wait()

	elapsed := time.Since(start)
	gap := secondStart.Sub(firstEnd)
	if gap < 35*time.Millisecond {
		t.Fatalf("esperava gap >= 35ms após término do 1º envio, obteve %v", gap)
	}
	if elapsed < 105*time.Millisecond {
		t.Fatalf("esperava tempo total >= 105ms, levou %v", elapsed)
	}
}

func TestOutboundPacerRespectsContextCancellationWhileQueued(t *testing.T) {
	p := newOutboundPacer(10*time.Millisecond, 0, 0)
	started := make(chan struct{})
	release := make(chan struct{})

	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		_ = p.run(context.Background(), func() error {
			close(started)
			<-release
			return nil
		})
	}()
	<-started

	var ranSecond atomic.Bool
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancel()
	t0 := time.Now()
	err := p.run(ctx, func() error {
		ranSecond.Store(true)
		return nil
	})
	elapsed := time.Since(t0)

	close(release)
	wg.Wait()

	if err == nil {
		t.Fatal("esperava erro de cancelamento no segundo envio")
	}
	if ranSecond.Load() {
		t.Fatal("fn do segundo envio não deveria ter sido executada após cancelamento")
	}
	if elapsed > 120*time.Millisecond {
		t.Fatalf("cancelamento na fila demorou demais: %v", elapsed)
	}
}

func TestOutboundPacerPreCancelledContextNeverRunsFn(t *testing.T) {
	p := newOutboundPacer(50*time.Millisecond, 0, 0)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	var ran atomic.Bool
	err := p.run(ctx, func() error {
		ran.Store(true)
		return nil
	})
	if err == nil {
		t.Fatal("esperava erro para contexto já cancelado")
	}
	if ran.Load() {
		t.Fatal("fn não deveria ser executada para contexto já cancelado")
	}
}

func TestOutboundPacerComposingDurationScalesWithTextLength(t *testing.T) {
	pZero := newOutboundPacer(0, 0, 0)
	if got := pZero.composingDuration(285); got != 0 {
		t.Fatalf("composingDuration(285) com delay 0 = %v, want 0", got)
	}

	p := newOutboundPacer(2*time.Second, 0, 1500*time.Millisecond)

	short := p.composingDuration(0)
	if short < 1500*time.Millisecond || short > 2250*time.Millisecond {
		t.Fatalf("composingDuration(0) = %v fora de [1.5s, 2.25s]", short)
	}

	welcome := p.composingDuration(285)
	if welcome < 3780*time.Millisecond || welcome > 4530*time.Millisecond {
		t.Fatalf("composingDuration(285) = %v fora de [3.78s, 4.53s]", welcome)
	}

	huge := p.composingDuration(2000)
	if huge < 4000*time.Millisecond || huge > 4750*time.Millisecond {
		t.Fatalf("composingDuration(2000) = %v fora de [4.0s, 4.75s]", huge)
	}
}

func TestConfigureDeviceProps(t *testing.T) {
	configureDeviceProps()
	if got := store.DeviceProps.GetOs(); got != "Linux" {
		t.Fatalf("DeviceProps.Os = %q, want Linux", got)
	}
	if got := store.DeviceProps.GetPlatformType(); got != waCompanionReg.DeviceProps_CHROME {
		t.Fatalf("DeviceProps.PlatformType = %v, want CHROME", got)
	}
}

func TestBuildReactionMessageDMVsGroup(t *testing.T) {
	now := time.UnixMilli(1700000000000)

	for _, dmChat := range []string{"5531999999999@s.whatsapp.net", "123456789@lid"} {
		chatJID, err := types.ParseJID(dmChat)
		if err != nil {
			t.Fatalf("ParseJID(%q): %v", dmChat, err)
		}
		msg := buildReactionMessage(chatJID, ReactRequest{
			ChatID:    dmChat,
			MessageID: "MSG1",
			Sender:    dmChat,
			Emoji:     "🤔",
		}, now)
		key := msg.GetReactionMessage().GetKey()
		if key.Participant != nil {
			t.Fatalf("DM %q não deve preencher Key.Participant, obteve %q", dmChat, key.GetParticipant())
		}
		if key.GetRemoteJID() != dmChat || key.GetID() != "MSG1" || key.GetFromMe() {
			t.Fatalf("Key inesperada para DM %q: %+v", dmChat, key)
		}
		if msg.GetReactionMessage().GetText() != "🤔" || msg.GetReactionMessage().GetSenderTimestampMS() != now.UnixMilli() {
			t.Fatalf("ReactionMessage inesperada: %+v", msg.GetReactionMessage())
		}
	}

	groupChat := "120363000000000000@g.us"
	groupJID, err := types.ParseJID(groupChat)
	if err != nil {
		t.Fatalf("ParseJID(%q): %v", groupChat, err)
	}
	groupMsg := buildReactionMessage(groupJID, ReactRequest{
		ChatID:    groupChat,
		MessageID: "MSG2",
		Sender:    "5531999999999@s.whatsapp.net",
		Emoji:     "👍",
	}, now)
	if got := groupMsg.GetReactionMessage().GetKey().GetParticipant(); got != "5531999999999@s.whatsapp.net" {
		t.Fatalf("grupo deve preencher Key.Participant, obteve %q", got)
	}
}

func TestPacerReadAndReactDelays(t *testing.T) {
	pZero := newOutboundPacer(0, 0, 0)
	if got := pZero.readDelayDuration(); got != 0 {
		t.Fatalf("readDelayDuration com composingDelay=0 = %v, want 0", got)
	}
	if got := pZero.reactDelayDuration(); got != 0 {
		t.Fatalf("reactDelayDuration com composingDelay=0 = %v, want 0", got)
	}

	p := newOutboundPacer(2*time.Second, 0, 1500*time.Millisecond)
	for i := 0; i < 100; i++ {
		rd := p.readDelayDuration()
		if rd < 400*time.Millisecond || rd > 900*time.Millisecond {
			t.Fatalf("readDelayDuration() = %v fora de [400ms, 900ms]", rd)
		}
		reactD := p.reactDelayDuration()
		if reactD < 600*time.Millisecond || reactD > 1350*time.Millisecond {
			t.Fatalf("reactDelayDuration() = %v fora de [600ms, 1350ms]", reactD)
		}
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	t0 := time.Now()
	if err := p.sleepReadDelay(ctx); err == nil {
		t.Fatal("sleepReadDelay deveria retornar erro para ctx cancelado")
	}
	if err := p.sleepReactDelay(ctx); err == nil {
		t.Fatal("sleepReactDelay deveria retornar erro para ctx cancelado")
	}
	if time.Since(t0) > 50*time.Millisecond {
		t.Fatalf("sleep cancelado demorou demais: %v", time.Since(t0))
	}
}

type fakePresenceClient struct {
	events []string
}

func (f *fakePresenceClient) MarkRead(_ context.Context, ids []types.MessageID, _ time.Time, _ types.JID, _ types.JID, _ ...types.ReceiptType) error {
	f.events = append(f.events, "mark_read:"+string(ids[0]))
	return nil
}

func (f *fakePresenceClient) SendChatPresence(_ context.Context, _ types.JID, state types.ChatPresence, _ types.ChatPresenceMedia) error {
	f.events = append(f.events, "chat_presence:"+string(state))
	return nil
}

func TestSendProtocolSequence(t *testing.T) {
	jid, _ := types.ParseJID("5531999999999@s.whatsapp.net")
	fake := &fakePresenceClient{}
	p := newOutboundPacer(0, 0, 0)

	err := prepareSendPresence(context.Background(), p, fake, jid, "MSG99", "5531999999999@s.whatsapp.net", 42)
	if err != nil {
		t.Fatalf("prepareSendPresence retornou erro: %v", err)
	}
	want := []string{"mark_read:MSG99", "chat_presence:composing", "chat_presence:paused"}
	if len(fake.events) != len(want) {
		t.Fatalf("sequência = %v, want %v", fake.events, want)
	}
	for i := range want {
		if fake.events[i] != want[i] {
			t.Fatalf("passo %d = %q, want %q (sequência %v)", i, fake.events[i], want[i], fake.events)
		}
	}
}
