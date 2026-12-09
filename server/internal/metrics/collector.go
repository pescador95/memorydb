package metrics

import (
	"context"
	"fmt"
	"time"
)

// StorageStatsSource fornece estatísticas do armazenamento.
type StorageStatsSource interface {
	Len() int64
	Usage() int64
}

// IdempotencyStatsSource fornece estatísticas do executor de idempotência.
type IdempotencyStatsSource interface {
	Len() int
	MemoryUsage() int64
}

// Collector atualiza periodicamente as métricas de armazenamento.
type Collector struct {
	metrics     *Metrics
	storage     StorageStatsSource
	idempotency IdempotencyStatsSource
	interval    time.Duration
}

// NewCollector cria um coletor de estatísticas.
// O intervalo deve ser positivo.
func NewCollector(
	metrics *Metrics,
	storage StorageStatsSource,
	idempotency IdempotencyStatsSource,
	interval time.Duration,
) (*Collector, error) {
	if metrics == nil {
		return nil, fmt.Errorf("metrics cannot be nil")
	}

	if storage == nil {
		return nil, fmt.Errorf("storage cannot be nil")
	}

	if idempotency == nil {
		return nil, fmt.Errorf("idempotency source cannot be nil")
	}

	if interval <= 0 {
		return nil, fmt.Errorf("collection interval must be positive")
	}

	return &Collector{
		metrics:     metrics,
		storage:     storage,
		idempotency: idempotency,
		interval:    interval,
	}, nil
}

// Run coleta as estatísticas imediatamente e depois periodicamente.
// O método retorna quando o contexto é cancelado.
func (c *Collector) Run(ctx context.Context) error {
	if ctx == nil {
		return fmt.Errorf("collector context cannot be nil")
	}

	c.collect()

	ticker := time.NewTicker(c.interval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
			c.collect()
		}
	}
}

func (c *Collector) collect() {
	c.metrics.SetStorageStats(
		c.storage.Len(),
		c.storage.Usage(),
	)

	c.metrics.SetIdempotencyStats(
		int64(c.idempotency.Len()),
		c.idempotency.MemoryUsage(),
	)
}
