package main

import (
	"context"
	"math/rand/v2"
	"sync"
	"time"
)

// outboundPacer serializa e cadencia todas as operações de escrita no WhatsApp
// (/send e /react), impedindo rajadas simultâneas que disparam banimento
// automático da Meta.
type outboundPacer struct {
	mu             sync.Mutex
	lastSent       time.Time
	minGap         time.Duration
	maxJitter      time.Duration
	composingDelay time.Duration
}

func newOutboundPacer(minGap, maxJitter, composingDelay time.Duration) *outboundPacer {
	return &outboundPacer{
		minGap:         minGap,
		maxJitter:      maxJitter,
		composingDelay: composingDelay,
	}
}

// waitTurn aguarda a vez respeitando minGap + jitter aleatório. Se o contexto
// da requisição HTTP expirar ou for cancelado, retorna imediatamente sem
// avançar lastSent (evitando envios duplicados).
func (p *outboundPacer) waitTurn(ctx context.Context) error {
	if p == nil || (p.minGap <= 0 && p.maxJitter <= 0) {
		return ctx.Err()
	}
	p.mu.Lock()
	defer p.mu.Unlock()

	if !p.lastSent.IsZero() {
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
	p.lastSent = time.Now()
	return nil
}

// sleepComposing aguarda um intervalo humano curto após sinalizar "digitando...".
func (p *outboundPacer) sleepComposing(ctx context.Context) error {
	if p == nil || p.composingDelay <= 0 {
		return ctx.Err()
	}
	timer := time.NewTimer(p.composingDelay)
	select {
	case <-timer.C:
		return nil
	case <-ctx.Done():
		timer.Stop()
		return ctx.Err()
	}
}
