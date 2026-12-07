package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"go.mau.fi/whatsmeow"
	waProto "go.mau.fi/whatsmeow/binary/proto"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	waLog "go.mau.fi/whatsmeow/util/log"
	"google.golang.org/protobuf/proto"
)

func TestHandleEventIgnoresHistorySync(t *testing.T) {
	bridge := &Bridge{}

	bridge.handleEvent(&events.HistorySync{})
}

func TestHandleHealthReportsMissingSession(t *testing.T) {
	bridge := bridgeWithoutSession()
	recorder := httptest.NewRecorder()

	bridge.handleHealth(recorder, httptest.NewRequest(http.MethodGet, "/health", nil))

	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d, want %d", recorder.Code, http.StatusServiceUnavailable)
	}
	var response HealthResponse
	if err := json.NewDecoder(recorder.Body).Decode(&response); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if response.Status != "unavailable" || response.LoggedIn {
		t.Fatalf("unexpected health response: %#v", response)
	}
	if response.APIError == nil || response.Code != "whatsapp_session_missing" {
		t.Fatalf("error = %#v, want whatsapp_session_missing", response.APIError)
	}
}

func TestLoggedOutReasonReachesHealth(t *testing.T) {
	bridge := bridgeWithoutSession()
	bridge.handleEvent(&events.LoggedOut{
		Reason: events.ConnectFailureLoggedOut,
	})
	recorder := httptest.NewRecorder()

	bridge.handleHealth(recorder, httptest.NewRequest(http.MethodGet, "/health", nil))

	var response HealthResponse
	if err := json.NewDecoder(recorder.Body).Decode(&response); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if response.APIError == nil || response.Code != "whatsapp_logged_out" {
		t.Fatalf("error = %#v, want whatsapp_logged_out", response.APIError)
	}
	if !strings.Contains(response.Message, "401") || !strings.Contains(response.Message, "novo pareamento") {
		t.Fatalf("error message = %q, want logout reason and recovery action", response.Message)
	}
}

func TestHandleSendReturnsExplicitSessionFailure(t *testing.T) {
	bridge := bridgeWithoutSession()
	recorder := httptest.NewRecorder()
	request := httptest.NewRequest(
		http.MethodPost,
		"/send",
		strings.NewReader(`{"chat_id":"5511999999999@s.whatsapp.net","text":"oi"}`),
	)

	bridge.handleSend(recorder, request)

	if recorder.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d, want %d", recorder.Code, http.StatusServiceUnavailable)
	}
	var response ErrorResponse
	if err := json.NewDecoder(recorder.Body).Decode(&response); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if response.OK || response.Code != "whatsapp_session_missing" {
		t.Fatalf("unexpected error response: %#v", response)
	}
}

func bridgeWithoutSession() *Bridge {
	return &Bridge{
		client: &whatsmeow.Client{Store: &store.Device{}},
	}
}

func TestClassifyDocumentMedia(t *testing.T) {
	tests := []struct {
		name         string
		rawMime      string
		fileName     string
		wantType     string
		wantMimeType string
	}{
		{
			name:         "keeps explicit audio mime",
			rawMime:      "audio/mpeg",
			fileName:     "reuniao.bin",
			wantType:     "audio",
			wantMimeType: "audio/mpeg",
		},
		{
			name:         "normalizes mime parameters",
			rawMime:      "audio/ogg; codecs=opus",
			fileName:     "gravacao.ogg",
			wantType:     "audio",
			wantMimeType: "audio/ogg",
		},
		{
			name:         "infers audio from octet stream file name",
			rawMime:      "application/octet-stream",
			fileName:     "REUNIAO.MP3",
			wantType:     "audio",
			wantMimeType: "audio/mpeg",
		},
		{
			name:         "infers audio from generic ogg mime",
			rawMime:      "application/ogg",
			fileName:     "mensagem.opus",
			wantType:     "audio",
			wantMimeType: "audio/ogg",
		},
		{
			name:         "infers image from empty mime",
			rawMime:      "",
			fileName:     "foto.webp",
			wantType:     "imagem",
			wantMimeType: "image/webp",
		},
		{
			name:         "keeps pdf as document",
			rawMime:      "application/pdf",
			fileName:     "contrato.pdf",
			wantType:     "documento",
			wantMimeType: "application/pdf",
		},
		{
			name:         "keeps unknown binary as document",
			rawMime:      "application/octet-stream",
			fileName:     "arquivo.bin",
			wantType:     "documento",
			wantMimeType: "application/octet-stream",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			gotType, gotMimeType := classifyDocumentMedia(tt.rawMime, tt.fileName)
			if gotType != tt.wantType {
				t.Fatalf("media type = %q, want %q", gotType, tt.wantType)
			}
			if gotMimeType != tt.wantMimeType {
				t.Fatalf("mime type = %q, want %q", gotMimeType, tt.wantMimeType)
			}
		})
	}
}

func TestNormalizeStickerMime(t *testing.T) {
	tests := []struct {
		name string
		raw  string
		want string
	}{
		{name: "defaults empty mime to webp", raw: "", want: "image/webp"},
		{name: "normalizes mime parameters", raw: "image/webp; codecs=vp8", want: "image/webp"},
		{name: "keeps explicit lottie mime", raw: "application/x-tgsticker", want: "application/x-tgsticker"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := normalizeStickerMime(tt.raw)
			if got != tt.want {
				t.Fatalf("mime = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestShouldRequestMediaRetry(t *testing.T) {
	tests := []struct {
		name string
		err  error
		want bool
	}{
		{
			name: "http 404",
			err:  whatsmeow.ErrMediaDownloadFailedWith404,
			want: true,
		},
		{
			name: "wrapped dns not found",
			err: fmt.Errorf(
				"failed to download media from last host: %w",
				&net.DNSError{Err: "no such host", Name: "a.whatsapp.net", IsNotFound: true},
			),
			want: true,
		},
		{
			name: "string no such host fallback",
			err:  fmt.Errorf("lookup a.whatsapp.net on 127.0.0.11:53: no such host"),
			want: true,
		},
		{
			name: "download timeout",
			err:  context.DeadlineExceeded,
			want: true,
		},
		{
			name: "invalid media hmac",
			err:  whatsmeow.ErrInvalidMediaHMAC,
			want: true,
		},
		{
			name: "wrapped invalid media hmac",
			err:  fmt.Errorf("failed to download media from last host: %w", whatsmeow.ErrInvalidMediaHMAC),
			want: true,
		},
		{
			name: "unrelated error",
			err:  fmt.Errorf("connection reset by peer"),
			want: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := shouldRequestMediaRetry(tt.err)
			if got != tt.want {
				t.Fatalf("shouldRequestMediaRetry() = %v, want %v", got, tt.want)
			}
		})
	}
}

func TestMediaTooLargeAndFailedPayloads(t *testing.T) {
	base := IncomingWebhook{
		ChatID:    "5531999990000@s.whatsapp.net",
		From:      "5531999990000@s.whatsapp.net",
		MessageID: "MSG123",
		Tipo:      "video",
		Mime:      "video/mp4",
		Dados:     "abc",
		Caminho:   "/tmp/x",
		Legenda:   "legenda",
	}

	tooLarge := mediaUnavailablePayload(base, mediaTooLargeText("video", 62<<20))
	if tooLarge.Tipo != "midia_indisponivel" {
		t.Fatalf("tipo = %q, want midia_indisponivel", tooLarge.Tipo)
	}
	if tooLarge.Mime != "" || tooLarge.Dados != "" || tooLarge.Caminho != "" || tooLarge.Legenda != "" {
		t.Fatalf("campos de mídia deveriam estar limpos: %#v", tooLarge)
	}
	if !strings.Contains(tooLarge.Text, "esse vídeo") || !strings.Contains(tooLarge.Text, "50 MB") || !strings.Contains(tooLarge.Text, "62 MB") {
		t.Fatalf("texto inesperado para vídeo grande: %q", tooLarge.Text)
	}

	tooLargeUnknown := mediaTooLargeText("documento", 0)
	if !strings.Contains(tooLargeUnknown, "esse documento") || !strings.Contains(tooLargeUnknown, "50 MB") {
		t.Fatalf("texto inesperado para documento grande sem tamanho: %q", tooLargeUnknown)
	}

	failed := mediaDownloadFailedText("audio")
	if !strings.Contains(failed, "esse áudio") || !strings.Contains(failed, "reenviar") {
		t.Fatalf("texto inesperado para falha de áudio: %q", failed)
	}
}

func TestScheduleMediaUnavailableFallbackDeliversOnTimeoutAndSkipsIfConsumed(t *testing.T) {
	origDelay := mediaRetryFallbackDelay
	mediaRetryFallbackDelay = 25 * time.Millisecond
	t.Cleanup(func() { mediaRetryFallbackDelay = origDelay })

	received := make(chan IncomingWebhook, 4)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var p IncomingWebhook
		if err := json.NewDecoder(r.Body).Decode(&p); err == nil {
			received <- p
		}
		w.WriteHeader(http.StatusOK)
	}))
	t.Cleanup(srv.Close)

	b := &Bridge{
		cfg: Config{
			DBPath:   filepath.Join(t.TempDir(), "session.db"),
			GleamURL: srv.URL,
			Token:    strings.Repeat("a", 32),
		},
		pendingMediaRetries: make(map[string]mediaRetryPending),
		mediaRetryAttempts:  make(map[string]int),
	}
	if err := b.initQueueDB(); err != nil {
		t.Fatalf("initQueueDB falhou: %v", err)
	}
	t.Cleanup(func() { b.queueDB.Close() })

	chat := types.NewJID("5531999990000", types.DefaultUserServer)

	// Caso 1: retry expira sem resposta -> fallback é entregue ao Gleam.
	msgID1 := types.MessageID("RETRY_TIMEOUT_1")
	key1 := mediaRetryKey(chat, msgID1)
	b.retryMu.Lock()
	b.pendingMediaRetries[key1] = mediaRetryPending{kind: "audio"}
	b.mediaRetryAttempts[key1] = 1
	b.retryMu.Unlock()

	fb1 := mediaUnavailablePayload(IncomingWebhook{
		ChatID:    chat.String(),
		From:      chat.String(),
		MessageID: string(msgID1),
	}, mediaDownloadFailedText("audio"))
	b.scheduleMediaUnavailableFallback(fb1, chat, msgID1)

	// Caso 2: retry já consumido antes do timeout -> nada é entregue.
	msgID2 := types.MessageID("RETRY_CONSUMED_2")
	fb2 := mediaUnavailablePayload(IncomingWebhook{
		ChatID:    chat.String(),
		From:      chat.String(),
		MessageID: string(msgID2),
	}, mediaDownloadFailedText("audio"))
	b.scheduleMediaUnavailableFallback(fb2, chat, msgID2)

	select {
	case got := <-received:
		if got.MessageID != string(msgID1) || got.Tipo != "midia_indisponivel" {
			t.Fatalf("payload inesperado: %#v", got)
		}
	case <-time.After(500 * time.Millisecond):
		t.Fatalf("timeout esperando fallback para %s", msgID1)
	}

	select {
	case extra := <-received:
		t.Fatalf("não esperava segundo fallback, recebeu: %#v", extra)
	case <-time.After(80 * time.Millisecond):
	}
}

func TestMediaDownloadTimeout(t *testing.T) {
	if mediaDownloadTimeout("figurinha", 0) <= mediaDownloadTimeout("imagem", 0) {
		t.Fatalf("sticker timeout should be longer than image timeout")
	}
	// Um vídeo de 40 MiB precisa de mais que o prazo de uma foto pequena.
	video := mediaDownloadTimeout("video", 40<<20)
	if video < 40*time.Second {
		t.Fatalf("vídeo de 40 MiB com prazo curto demais: %v", video)
	}
	if got := mediaDownloadTimeout("documento", 1<<40); got != mediaTimeoutMax {
		t.Fatalf("prazo deve ter teto de %v, veio %v", mediaTimeoutMax, got)
	}
	if got := mediaDownloadTimeout("imagem", 200<<10); got > 10*time.Second {
		t.Fatalf("foto pequena deve desistir rápido, veio %v", got)
	}
}

func TestStickerPromptContext(t *testing.T) {
	sticker := &waProto.StickerMessage{
		IsAnimated:         proto.Bool(true),
		AccessibilityLabel: proto.String("personagem sorrindo"),
	}

	got := stickerPromptContext(sticker)
	for _, want := range []string{"figurinha/sticker", "animada", "personagem sorrindo"} {
		if !strings.Contains(got, want) {
			t.Fatalf("context %q does not contain %q", got, want)
		}
	}
}

func TestStickerThumbnailFallback(t *testing.T) {
	sticker := &waProto.StickerMessage{
		PngThumbnail: []byte{0x89, 0x50, 0x4e, 0x47},
	}

	data, mime, ok := stickerThumbnailFallback(sticker)
	if !ok {
		t.Fatal("expected thumbnail fallback")
	}
	if mime != "image/png" {
		t.Fatalf("mime = %q, want image/png", mime)
	}
	if string(data) != string(sticker.GetPngThumbnail()) {
		t.Fatalf("data = %v, want %v", data, sticker.GetPngThumbnail())
	}
}

func TestStickerThumbnailFallbackMissing(t *testing.T) {
	_, _, ok := stickerThumbnailFallback(&waProto.StickerMessage{})
	if ok {
		t.Fatal("did not expect thumbnail fallback")
	}
}

func TestStickerMetadataFallbackPayload(t *testing.T) {
	sticker := &waProto.StickerMessage{
		AccessibilityLabel: proto.String("personagem sorrindo"),
		Emojis:             proto.String("😀"),
		Width:              proto.Uint32(512),
		Height:             proto.Uint32(512),
	}
	payload := IncomingWebhook{
		ChatID:    "chat",
		From:      "sender",
		MessageID: "msg",
		Tipo:      "sticker",
		Mime:      "image/webp",
		Dados:     "abc",
		Legenda:   "contexto",
	}

	got := stickerMetadataFallbackPayload(payload, sticker)
	if got.Tipo != "midia_indisponivel" {
		t.Fatalf("tipo = %q, want midia_indisponivel", got.Tipo)
	}
	if got.Mime != "" || got.Dados != "" || got.Legenda != "" {
		t.Fatalf("media fields should be cleared: %#v", got)
	}
	for _, want := range []string{"mídia veio indisponível", "personagem sorrindo", "😀", "512x512"} {
		if !strings.Contains(got.Text, want) {
			t.Fatalf("fallback text %q does not contain %q", got.Text, want)
		}
	}
}

func TestParseWebPMuxFrameCount(t *testing.T) {
	info := "Canvas size: 512 x 512\nNumber of frames: 27\n"

	got, ok := parseWebPMuxFrameCount(info)
	if !ok {
		t.Fatal("expected frame count to parse")
	}
	if got != 27 {
		t.Fatalf("frame count = %d, want 27", got)
	}
}

func TestParseWebPMuxFrameCountMissing(t *testing.T) {
	got, ok := parseWebPMuxFrameCount("Canvas size: 512 x 512\n")
	if ok {
		t.Fatalf("expected parse failure, got %d", got)
	}
}

func TestSampleFrameIndicesAllFrames(t *testing.T) {
	got := sampleFrameIndices(4, maxAnimatedStickerFrames)
	want := []int{1, 2, 3, 4}

	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("indices = %v, want %v", got, want)
	}
}

func TestSampleFrameIndicesSpansAnimation(t *testing.T) {
	got := sampleFrameIndices(27, maxAnimatedStickerFrames)

	if len(got) != maxAnimatedStickerFrames {
		t.Fatalf("len(indices) = %d, want %d", len(got), maxAnimatedStickerFrames)
	}
	if got[0] != 1 {
		t.Fatalf("first index = %d, want 1", got[0])
	}
	if got[len(got)-1] != 27 {
		t.Fatalf("last index = %d, want 27", got[len(got)-1])
	}
	for i := 1; i < len(got); i++ {
		if got[i] <= got[i-1] {
			t.Fatalf("indices should be strictly increasing: %v", got)
		}
	}
}

func TestContactSheetGrid(t *testing.T) {
	tests := []struct {
		frameCount int
		wantCols   int
		wantRows   int
	}{
		{frameCount: 1, wantCols: 1, wantRows: 1},
		{frameCount: 3, wantCols: 3, wantRows: 1},
		{frameCount: 16, wantCols: 4, wantRows: 4},
	}

	for _, tt := range tests {
		t.Run(fmt.Sprintf("%d_frames", tt.frameCount), func(t *testing.T) {
			gotCols, gotRows := contactSheetGrid(tt.frameCount)
			if gotCols != tt.wantCols || gotRows != tt.wantRows {
				t.Fatalf("grid = %dx%d, want %dx%d", gotCols, gotRows, tt.wantCols, tt.wantRows)
			}
		})
	}
}

func TestAttachMediaFileReplacesInlineData(t *testing.T) {
	b := &Bridge{}
	payload := IncomingWebhook{ChatID: "chat", Mime: "audio/ogg", Dados: "resto"}
	data := []byte("conteudo binario")

	if !b.attachMediaFile(&payload, "audio", "", data) {
		t.Fatal("attachMediaFile falhou")
	}
	defer os.Remove(payload.Caminho)

	if payload.Dados != "" {
		t.Fatalf("Dados deveria ficar vazio, veio %q", payload.Dados)
	}
	if !strings.HasPrefix(filepath.Base(payload.Caminho), mediaTempPrefix+"audio_") {
		t.Fatalf("caminho sem prefixo esperado: %s", payload.Caminho)
	}
	gravado, err := os.ReadFile(payload.Caminho)
	if err != nil {
		t.Fatalf("lendo arquivo: %v", err)
	}
	if string(gravado) != string(data) {
		t.Fatalf("conteudo gravado diferente: %q", gravado)
	}
}

func TestCleanupOrphanMediaFiles(t *testing.T) {
	dir := t.TempDir()
	antigo := filepath.Join(dir, mediaTempPrefix+"imagem_antigo")
	localAntigo := filepath.Join(dir, "amelie_local_antigo")
	recente := filepath.Join(dir, mediaTempPrefix+"imagem_recente")
	alheio := filepath.Join(dir, "outro_arquivo")
	for _, path := range []string{antigo, localAntigo, recente, alheio} {
		if err := os.WriteFile(path, []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	velho := time.Now().Add(-48 * time.Hour)
	for _, path := range []string{antigo, localAntigo, alheio} {
		if err := os.Chtimes(path, velho, velho); err != nil {
			t.Fatal(err)
		}
	}

	cleanupOrphanMediaFiles(dir, orphanMediaMaxAge)

	if _, err := os.Stat(antigo); !os.IsNotExist(err) {
		t.Fatalf("arquivo órfão antigo deveria ter sido removido: %v", err)
	}
	if _, err := os.Stat(localAntigo); !os.IsNotExist(err) {
		t.Fatalf("arquivo órfão local antigo deveria ter sido removido: %v", err)
	}
	if _, err := os.Stat(recente); err != nil {
		t.Fatalf("arquivo recente deveria permanecer: %v", err)
	}
	if _, err := os.Stat(alheio); err != nil {
		t.Fatalf("arquivo sem prefixo deveria permanecer: %v", err)
	}
}

func TestCleanPhoneNumber(t *testing.T) {
	tests := []struct {
		input string
		want  string
	}{
		{"+55 (31) 98888-0000", "5531988880000"},
		{"31988880000", "5531988880000"},
		{"5531988880000", "5531988880000"},
		{"031988880000", "5531988880000"},
		{"(11) 97777-6666", "5511977776666"},
		{"(21) 3333-4444", "552133334444"},
		{"12025550123", "5512025550123"}, // 12 é DDD SP
		{"+55 (31) 7123-4567", "5531971234567"},
		{"3171234567", "5531971234567"},
		{"553171234567", "5531971234567"},
		{"(31) 8888-1234", "5531988881234"},
		{"(31) 6888-1234", "5531968881234"},
		{"+55 (21) 2222-3333", "552122223333"},
		{"+55 (21) 4444-5555", "552144445555"},
		{"+55 (21) 5555-6666", "552155556666"},
	}
	for _, tc := range tests {
		got := cleanPhoneNumber(tc.input)
		if got != tc.want {
			t.Errorf("cleanPhoneNumber(%q) = %q, want %q", tc.input, got, tc.want)
		}
	}
}

func TestSamePhoneNumber(t *testing.T) {
	tests := []struct {
		a    string
		b    string
		want bool
	}{
		{"5531971234567", "553171234567", true},
		{"553171234567", "5531971234567", true},
		{"31971234567", "553171234567", true},
		{"3171234567", "5531971234567", true},
		{"+55 (31) 97123-4567", "553171234567", true},
		{"5531988880000", "5531988880000", true},
		{"5531988880000", "5531977770000", false},
		{"5531988880000", "5511988880000", false},
		{"552133334444", "5521933334444", false},
	}
	for _, tc := range tests {
		got := samePhoneNumber(tc.a, tc.b)
		if got != tc.want {
			t.Errorf("samePhoneNumber(%q, %q) = %v, want %v", tc.a, tc.b, got, tc.want)
		}
	}
}

func TestHandlePairPhoneRequiresPhone(t *testing.T) {
	bridge := &Bridge{}
	recorder := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/pair-phone", strings.NewReader(`{}`))
	bridge.handlePairPhone(recorder, req)

	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("status = %d, want %d", recorder.Code, http.StatusBadRequest)
	}
	var resp PairPhoneResponse
	if err := json.NewDecoder(recorder.Body).Decode(&resp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if resp.OK || !strings.Contains(resp.Error, "não informado") {
		t.Fatalf("unexpected resp: %#v", resp)
	}
}

func TestHandlePairPhoneMethodNotAllowed(t *testing.T) {
	bridge := &Bridge{}
	recorder := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodDelete, "/pair-phone", nil)
	bridge.handlePairPhone(recorder, req)

	if recorder.Code != http.StatusMethodNotAllowed {
		t.Fatalf("status = %d, want %d", recorder.Code, http.StatusMethodNotAllowed)
	}
}

func TestNotifyGleamEvent(t *testing.T) {
	received := make(chan string, 1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/webhook/bridge-event" {
			t.Errorf("path = %q, want /webhook/bridge-event", r.URL.Path)
		}
		if r.Header.Get(bridgeTokenHeader) != testBridgeToken {
			t.Error("evento sem autenticação")
		}
		var payload map[string]interface{}
		_ = json.NewDecoder(r.Body).Decode(&payload)
		if evt, ok := payload["evento"].(string); ok {
			received <- evt
		}
		w.WriteHeader(http.StatusOK)
	}))
	defer server.Close()

	bridge := &Bridge{
		cfg: Config{
			GleamURL: server.URL + "/webhook",
			Token:    testBridgeToken,
		},
	}
	bridge.notifyGleamEvent(map[string]interface{}{
		"evento": "pairing_code",
		"code":   "1234-5678",
		"phone":  "5531999990000",
	})

	select {
	case evt := <-received:
		if evt != "pairing_code" {
			t.Fatalf("received = %q, want pairing_code", evt)
		}
	case <-time.After(2 * time.Second):
		t.Fatalf("timeout esperando evento")
	}
}

func TestAvisoDeVoltaSoDepoisDeQueda(t *testing.T) {
	received := make(chan string, 4)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var payload map[string]interface{}
		_ = json.NewDecoder(r.Body).Decode(&payload)
		if evt, ok := payload["evento"].(string); ok {
			received <- evt
		}
		w.WriteHeader(http.StatusOK)
	}))
	defer server.Close()

	bridge := &Bridge{cfg: Config{GleamURL: server.URL + "/webhook", Token: testBridgeToken}}
	esperar := func(want string) {
		t.Helper()
		select {
		case evt := <-received:
			if evt != want {
				t.Fatalf("evento = %q, want %q", evt, want)
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("timeout esperando %s", want)
		}
	}
	nada := func() {
		t.Helper()
		select {
		case evt := <-received:
			t.Fatalf("evento inesperado %q", evt)
		case <-time.After(300 * time.Millisecond):
		}
	}

	// Reconexão sem aviso de queda: silêncio.
	bridge.handleEvent(&events.Connected{})
	nada()

	bridge.notifyGleamEvent(map[string]interface{}{"evento": "whatsapp_down", "motivo": "x"})
	esperar("whatsapp_down")
	bridge.handleEvent(&events.Connected{})
	esperar("whatsapp_up")

	// Só uma vez por queda.
	bridge.handleEvent(&events.Connected{})
	nada()
}

func TestAvisoDeVoltaNaoEntregueFicaPendente(t *testing.T) {
	antigos := notifyRetryDelays
	notifyRetryDelays = []time.Duration{10 * time.Millisecond}
	defer func() { notifyRetryDelays = antigos }()

	var falhar atomic.Bool
	falhar.Store(true)
	received := make(chan string, 4)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if falhar.Load() {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		var payload map[string]interface{}
		_ = json.NewDecoder(r.Body).Decode(&payload)
		received <- payload["evento"].(string)
		w.WriteHeader(http.StatusOK)
	}))
	defer server.Close()

	bridge := &Bridge{cfg: Config{GleamURL: server.URL + "/webhook", Token: testBridgeToken}}
	bridge.avisoQuedaPendente.Store(true) // como no início do processo

	// Gleam ainda fora do ar: o aviso se perde, mas fica pendente.
	bridge.handleEvent(&events.Connected{})
	deadline := time.Now().Add(2 * time.Second)
	for !bridge.avisoQuedaPendente.Load() {
		if time.Now().After(deadline) {
			t.Fatal("aviso de volta não voltou a ficar pendente")
		}
		time.Sleep(5 * time.Millisecond)
	}

	falhar.Store(false)
	bridge.handleEvent(&events.Connected{})
	select {
	case evt := <-received:
		if evt != "whatsapp_up" {
			t.Fatalf("evento = %q, want whatsapp_up", evt)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timeout esperando whatsapp_up")
	}
}

func TestFalhaDeVoltaAntigaNaoReligaPendencia(t *testing.T) {
	bridge := &Bridge{}
	bridge.geracaoVolta = 2

	// O aviso 1 desistiu depois de o aviso 2 já ter sido enfileirado.
	bridge.voltaNaoEntregue(1)
	if bridge.avisoQuedaPendente.Load() {
		t.Fatal("falha de aviso antigo religou a pendência")
	}

	bridge.voltaNaoEntregue(2)
	if !bridge.avisoQuedaPendente.Load() {
		t.Fatal("falha do aviso atual não religou a pendência")
	}
}

func TestVoltaDescartadaComFilaCheiaFicaPendente(t *testing.T) {
	bridge := &Bridge{cfg: Config{GleamURL: "http://127.0.0.1:1/webhook"}}
	bridge.eventos = make(chan eventoGleam) // sem leitor: toda inserção falha
	bridge.avisoQuedaPendente.Store(true)

	bridge.avisarVolta()
	if !bridge.avisoQuedaPendente.Load() {
		t.Fatal("aviso de volta descartado não ficou pendente")
	}
}

func TestEventosChegamAoGleamEmOrdem(t *testing.T) {
	antigos := notifyRetryDelays
	notifyRetryDelays = []time.Duration{50 * time.Millisecond}
	defer func() { notifyRetryDelays = antigos }()

	var primeira atomic.Bool
	primeira.Store(true)
	received := make(chan string, 4)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// A primeira tentativa (o aviso de queda) falha e precisa de retentativa.
		if primeira.CompareAndSwap(true, false) {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		var payload map[string]interface{}
		_ = json.NewDecoder(r.Body).Decode(&payload)
		received <- payload["evento"].(string)
		w.WriteHeader(http.StatusOK)
	}))
	defer server.Close()

	bridge := &Bridge{cfg: Config{GleamURL: server.URL + "/webhook", Token: testBridgeToken}}
	bridge.notifyGleamEvent(map[string]interface{}{"evento": "whatsapp_down", "motivo": "x"})
	bridge.handleEvent(&events.Connected{})

	for _, want := range []string{"whatsapp_down", "whatsapp_up"} {
		select {
		case evt := <-received:
			if evt != want {
				t.Fatalf("evento = %q, want %q", evt, want)
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("timeout esperando %s", want)
		}
	}
}

func TestHandleResetSessionMethodNotAllowed(t *testing.T) {
	bridge := &Bridge{}
	recorder := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/reset-session", nil)
	bridge.handleResetSession(recorder, req)

	if recorder.Code != http.StatusMethodNotAllowed {
		t.Fatalf("status = %d, want %d", recorder.Code, http.StatusMethodNotAllowed)
	}
}

func TestHandleResetSessionSuccess(t *testing.T) {
	// O pairing code pós-reset roda numa goroutine com cliente de teste; adiada
	// para não disparar no meio de outros testes.
	resetPairingDelay = time.Hour
	bridge := bridgeWithoutSession()
	recorder := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/reset-session", strings.NewReader(`{"phone":"5531999990000"}`))
	bridge.handleResetSession(recorder, req)

	if recorder.Code != http.StatusOK {
		t.Fatalf("status = %d, want %d", recorder.Code, http.StatusOK)
	}
	var resp ResetSessionResponse
	if err := json.NewDecoder(recorder.Body).Decode(&resp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if !resp.OK || resp.Status != "session_reset_initiated" {
		t.Fatalf("unexpected resp: %#v", resp)
	}
}

func TestDeleteSessionStoreRecreatesDevice(t *testing.T) {
	dbLog := waLog.Stdout("Database", "WARN", true)
	container, err := sqlstore.New(context.Background(), "sqlite3", "file::memory:?_pragma=foreign_keys(1)", dbLog)
	if err != nil {
		t.Fatalf("new container: %v", err)
	}
	defer container.Close()

	device, err := container.GetFirstDevice(context.Background())
	if err != nil {
		t.Fatalf("first device: %v", err)
	}

	clientLog := waLog.Stdout("Client", "INFO", true)
	bridge := &Bridge{
		container: container,
		clientLog: clientLog,
		client:    whatsmeow.NewClient(device, clientLog),
	}

	bridge.deleteSessionStore()

	if bridge.client == nil || bridge.client.Store == nil {
		t.Fatalf("client or store is nil after deleteSessionStore")
	}
	if bridge.client.Store.Deleted {
		t.Fatalf("store is still marked deleted")
	}
	if bridge.client.Store.ID != nil {
		t.Fatalf("store ID should be nil")
	}
}

// O reset de sessão troca o cliente enquanto handlers e eventos o leem em
// outras goroutines. Com -race, a troca sem lock era acusada aqui.
func TestDeleteSessionStoreConcorrenteComLeitores(t *testing.T) {
	dbLog := waLog.Stdout("Database", "WARN", true)
	container, err := sqlstore.New(context.Background(), "sqlite3", "file:corrida?mode=memory&cache=shared&_pragma=foreign_keys(1)", dbLog)
	if err != nil {
		t.Fatalf("new container: %v", err)
	}
	defer container.Close()
	device, err := container.GetFirstDevice(context.Background())
	if err != nil {
		t.Fatalf("first device: %v", err)
	}
	clientLog := waLog.Stdout("Client", "ERROR", true)
	bridge := &Bridge{
		container: container,
		clientLog: clientLog,
		client:    whatsmeow.NewClient(device, clientLog),
	}

	parar := make(chan struct{})
	var leitores sync.WaitGroup
	for i := 0; i < 4; i++ {
		leitores.Add(1)
		go func() {
			defer leitores.Done()
			for {
				select {
				case <-parar:
					return
				default:
					_ = bridge.availabilityError()
				}
			}
		}()
	}
	for i := 0; i < 3; i++ {
		bridge.deleteSessionStore()
	}
	close(parar)
	leitores.Wait()

	if c := bridge.wa(); c == nil || c.Store == nil {
		t.Fatal("cliente ausente depois dos resets")
	}
}
