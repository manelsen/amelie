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
