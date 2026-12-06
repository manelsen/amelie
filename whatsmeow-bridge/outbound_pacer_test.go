package main

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"
	"time"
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
