package metrics

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeStorageStats struct {
	mu         sync.RWMutex
	entries    int64
	memoryUsed int64
}

func (f *fakeStorageStats) Len() int64 {
	f.mu.RLock()
	defer f.mu.RUnlock()
	return f.entries
}

func (f *fakeStorageStats) Usage() int64 {
	f.mu.RLock()
	defer f.mu.RUnlock()
	return f.memoryUsed
}

func (f *fakeStorageStats) set(entries, memoryUsed int64) {
	f.mu.Lock()
	defer f.mu.Unlock()

	f.entries = entries
	f.memoryUsed = memoryUsed
}

type fakeIdempotencyStats struct {
	mu         sync.RWMutex
	entries    int
	memoryUsed int64
}

func (f *fakeIdempotencyStats) Len() int {
	f.mu.RLock()
	defer f.mu.RUnlock()
	return f.entries
}

func (f *fakeIdempotencyStats) MemoryUsage() int64 {
	f.mu.RLock()
	defer f.mu.RUnlock()
	return f.memoryUsed
}

func (f *fakeIdempotencyStats) set(entries int, memoryUsed int64) {
	f.mu.Lock()
	defer f.mu.Unlock()

	f.entries = entries
	f.memoryUsed = memoryUsed
}

func TestNewCollectorValidatesDependencies(t *testing.T) {
	storage := &fakeStorageStats{}
	idempotency := &fakeIdempotencyStats{}
	metrics := New()

	tests := []struct {
		name        string
		metrics     *Metrics
		storage     StorageStatsSource
		idempotency IdempotencyStatsSource
		interval    time.Duration
	}{
		{
			name:        "nil metrics",
			storage:     storage,
			idempotency: idempotency,
			interval:    time.Second,
		},
		{
			name:        "nil storage",
			metrics:     metrics,
			idempotency: idempotency,
			interval:    time.Second,
		},
		{
			name:     "nil idempotency",
			metrics:  metrics,
			storage:  storage,
			interval: time.Second,
		},
		{
			name:        "invalid interval",
			metrics:     metrics,
			storage:     storage,
			idempotency: idempotency,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := NewCollector(
				tt.metrics,
				tt.storage,
				tt.idempotency,
				tt.interval,
			)

			if err == nil {
				t.Fatal("expected validation error")
			}
		})
	}
}

func TestCollectorRunCollectsImmediately(t *testing.T) {
	metrics := New()

	storage := &fakeStorageStats{
		entries:    10,
		memoryUsed: 2048,
	}

	idempotency := &fakeIdempotencyStats{
		entries:    5,
		memoryUsed: 1024,
	}

	collector, err := NewCollector(
		metrics,
		storage,
		idempotency,
		time.Hour,
	)
	if err != nil {
		t.Fatalf("NewCollector() error = %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)

	go func() {
		done <- collector.Run(ctx)
	}()

	cancel()

	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Run() error = %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("collector did not stop after cancellation")
	}

	assertMetricValues(t, metrics, []string{
		`memorydb_storage_entries 10`,
		`memorydb_storage_memory_used_bytes 2048`,
		`memorydb_idempotency_entries 5`,
		`memorydb_idempotency_memory_used_bytes 1024`,
	})
}

func TestCollectorRunUpdatesPeriodically(t *testing.T) {
	metrics := New()

	storage := &fakeStorageStats{
		entries:    1,
		memoryUsed: 100,
	}

	idempotency := &fakeIdempotencyStats{
		entries:    2,
		memoryUsed: 200,
	}

	collector, err := NewCollector(
		metrics,
		storage,
		idempotency,
		10*time.Millisecond,
	)
	if err != nil {
		t.Fatalf("NewCollector() error = %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)

	go func() {
		done <- collector.Run(ctx)
	}()

	storage.set(3, 300)
	idempotency.set(4, 400)

	deadline := time.Now().Add(time.Second)

	for time.Now().Before(deadline) {
		body := metricsBody(t, metrics)

		if strings.Contains(body, `memorydb_storage_entries 3`) &&
			strings.Contains(body, `memorydb_storage_memory_used_bytes 300`) &&
			strings.Contains(body, `memorydb_idempotency_entries 4`) &&
			strings.Contains(body, `memorydb_idempotency_memory_used_bytes 400`) {
			break
		}

		time.Sleep(5 * time.Millisecond)
	}

	cancel()

	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Run() error = %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("collector did not stop after cancellation")
	}

	assertMetricValues(t, metrics, []string{
		`memorydb_storage_entries 3`,
		`memorydb_storage_memory_used_bytes 300`,
		`memorydb_idempotency_entries 4`,
		`memorydb_idempotency_memory_used_bytes 400`,
	})
}

func TestCollectorRunRejectsNilContext(t *testing.T) {
	collector, err := NewCollector(
		New(),
		&fakeStorageStats{},
		&fakeIdempotencyStats{},
		time.Second,
	)
	if err != nil {
		t.Fatalf("NewCollector() error = %v", err)
	}

	if err := collector.Run(nil); err == nil {
		t.Fatal("expected error for nil context")
	}
}

func assertMetricValues(t *testing.T, metrics *Metrics, expected []string) {
	t.Helper()

	body := metricsBody(t, metrics)

	for _, value := range expected {
		if !strings.Contains(body, value) {
			t.Errorf("metrics output does not contain %q", value)
		}
	}
}

func metricsBody(t *testing.T, metrics *Metrics) string {
	t.Helper()

	response := httptest.NewRecorder()
	metrics.HTTPHandler().ServeHTTP(
		response,
		httptest.NewRequest(http.MethodGet, "/metrics", nil),
	)

	if response.Code != http.StatusOK {
		t.Fatalf("HTTP status = %d, want %d", response.Code, http.StatusOK)
	}

	return response.Body.String()
}
