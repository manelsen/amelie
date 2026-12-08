package main

import (
	"context"
	"math/rand/v2"
	"time"
)

// outboundPacer serializa e cadencia todas as operações de escrita no WhatsApp
// (/send e /react), impedindo rajadas simultâneas que disparam banimento
// automático da Meta.
type outboundPacer struct {
	sem            chan struct{}
	lastSent       time.Time
	minGap         time.Duration
	maxJitter      time.Duration
	composingDelay time.Duration
}

func newOutboundPacer(minGap, maxJitter, composingDelay time.Duration) *outboundPacer {
	return &outboundPacer{
		sem:            make(chan struct{}, 1),
		minGap:         minGap,
		maxJitter:      maxJitter,
		composingDelay: composingDelay,
	}
}

// run serializa a execução de fn respeitando minGap + jitter aleatório medidos
// a partir do término da operação anterior. Se o contexto da requisição HTTP
// expirar enquanto aguarda a fila ou a cadência, retorna ctx.Err() sem executar
// fn e sem avançar lastSent (evitando envios duplicados após timeout).
func (p *outboundPacer) run(ctx context.Context, fn func() error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if p == nil {
		return fn()
	}

	select {
	case p.sem <- struct{}{}:
		defer func() { <-p.sem }()
	case <-ctx.Done():
		return ctx.Err()
	}

	if !p.lastSent.IsZero() && (p.minGap > 0 || p.maxJitter > 0) {
		gap := p.minGap
		if p.maxJitter > 0 {
			gap += time.Duration(rand.Int64N(int64(p.maxJitter) + 1))
		}
		wait := time.Until(p.lastSent.Add(gap))
		if wait > 0 {
			timer := time.NewTimer(wait)
			select {
			case <-timer.C:
			case <-ctx.Done():
				timer.Stop()
				return ctx.Err()
			}
		}
	}

	if err := ctx.Err(); err != nil {
		return err
	}

	err := fn()
	p.lastSent = time.Now()
	return err
}

// composingDuration calcula uma pausa de "digitando..." proporcional ao tamanho
// do texto com jitter aleatório, evitando respostas instantâneas de centenas de
// caracteres por segundo. Retorna 0 quando composingDelay <= 0.
func (p *outboundPacer) composingDuration(textLen int) time.Duration {
	if p == nil || p.composingDelay <= 0 {
		return 0
	}
	base := p.composingDelay
	extra := time.Duration(max(0, textLen)) * 8 * time.Millisecond
	maxExtra := min(2500*time.Millisecond, base*2)
	if extra > maxExtra {
		extra = maxExtra
	}
	jitterMax := min(800*time.Millisecond, base/2)
	var jitter time.Duration
	if jitterMax > 0 {
		jitter = time.Duration(rand.Int64N(int64(jitterMax) + 1))
	}
	return base + extra + jitter
}

// sleepComposing aguarda um intervalo humano proporcional ao texto após sinalizar "digitando...".
func (p *outboundPacer) sleepComposing(ctx context.Context, textLen int) error {
	return sleepContext(ctx, p.composingDuration(textLen))
}

// readDelayDuration calcula uma pausa humana curta entre marcar a mensagem como
// lida e iniciar "digitando...". Retorna 0 quando composingDelay <= 0.
func (p *outboundPacer) readDelayDuration() time.Duration {
	if p == nil || p.composingDelay <= 0 {
		return 0
	}
	base := min(400*time.Millisecond, p.composingDelay/3)
	jitterMax := min(500*time.Millisecond, p.composingDelay/3)
	var jitter time.Duration
	if jitterMax > 0 {
		jitter = time.Duration(rand.Int64N(int64(jitterMax) + 1))
	}
	return base + jitter
}

func (p *outboundPacer) sleepReadDelay(ctx context.Context) error {
	return sleepContext(ctx, p.readDelayDuration())
}

// reactDelayDuration calcula uma pausa humana antes de enviar uma reação,
// evitando reações instantâneas (~50 ms) quando o pacer está ocioso.
func (p *outboundPacer) reactDelayDuration() time.Duration {
	if p == nil || p.composingDelay <= 0 {
		return 0
	}
	base := min(600*time.Millisecond, p.composingDelay/2)
	jitterMax := min(750*time.Millisecond, p.composingDelay/2)
	var jitter time.Duration
	if jitterMax > 0 {
		jitter = time.Duration(rand.Int64N(int64(jitterMax) + 1))
	}
	return base + jitter
}

func (p *outboundPacer) sleepReactDelay(ctx context.Context) error {
	return sleepContext(ctx, p.reactDelayDuration())
}

func sleepContext(ctx context.Context, d time.Duration) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if d <= 0 {
		return nil
	}
	timer := time.NewTimer(d)
	select {
	case <-timer.C:
		return nil
	case <-ctx.Done():
		timer.Stop()
		return ctx.Err()
	}
}
