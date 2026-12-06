package main

import (
	"context"
	"sync"
	"testing"
	"time"
)

func TestOutboundPacerEnforcesMinGap(t *testing.T) {
	p := newOutboundPacer(40*time.Millisecond, 10*time.Millisecond, 0)
	start := time.Now()

	var wg sync.WaitGroup
	for i := 0; i < 3; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if err := p.waitTurn(context.Background()); err != nil {
				t.Errorf("waitTurn falhou: %v", err)
			}
		}()
	}
	wg.Wait()

	elapsed := time.Since(start)
	// 3 envios exigem ao menos 2 intervalos de 40ms (= 80ms).
	if elapsed < 75*time.Millisecond {
		t.Fatalf("esperava ao menos 75ms para 3 envios, levou %v", elapsed)
	}
}

func TestOutboundPacerRespectsContextCancellation(t *testing.T) {
	p := newOutboundPacer(500*time.Millisecond, 0, 0)
	if err := p.waitTurn(context.Background()); err != nil {
		t.Fatalf("primeiro waitTurn falhou: %v", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancel()
	err := p.waitTurn(ctx)
	if err == nil {
		t.Fatal("esperava erro de cancelamento no segundo waitTurn")
	}
}
