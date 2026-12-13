package metrics

import (
	"net/http"
	"strings"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

const (
	OperationPing    = "PING"
	OperationGet     = "GET"
	OperationSet     = "SET"
	OperationDelete  = "DELETE"
	OperationUnknown = "UNKNOWN"

	ResultSuccess = "success"
	ResultError   = "error"
)

// Metrics concentra as métricas operacionais do MemoryDB.
//
// Cada instância possui seu próprio registry Prometheus.
type Metrics struct {
	registry *prometheus.Registry

	requestsReceived  *prometheus.CounterVec
	requestsCompleted *prometheus.CounterVec
	requestDuration   *prometheus.HistogramVec

	activeConnections   prometheus.Gauge
	rejectedConnections prometheus.Counter

	inFlightRequests         prometheus.Gauge
	processingMemoryReserved prometheus.Gauge
	protocolErrors           prometheus.Counter

	storageEntries        prometheus.Gauge
	storageMemoryUsed     prometheus.Gauge
	idempotencyEntries    prometheus.Gauge
	idempotencyMemoryUsed prometheus.Gauge
}

// New cria uma instância independente de métricas.
func New() *Metrics {
	registry := prometheus.NewRegistry()

	m := &Metrics{
		registry: registry,

		requestsReceived: prometheus.NewCounterVec(
			prometheus.CounterOpts{
				Name: "memorydb_requests_received_total",
				Help: "Total de requests recebidas pelo MemoryDB.",
			},
			[]string{"operation"},
		),

		requestsCompleted: prometheus.NewCounterVec(
			prometheus.CounterOpts{
				Name: "memorydb_requests_completed_total",
				Help: "Total de requests que tiveram suas respostas transmitidas.",
			},
			[]string{"operation", "result"},
		),

		requestDuration: prometheus.NewHistogramVec(
			prometheus.HistogramOpts{
				Name:    "memorydb_request_duration_seconds",
				Help:    "Duração do processamento e transmissão das respostas.",
				Buckets: prometheus.DefBuckets,
			},
			[]string{"operation"},
		),

		activeConnections: prometheus.NewGauge(
			prometheus.GaugeOpts{
				Name: "memorydb_active_connections",
				Help: "Quantidade atual de conexões TCP ativas.",
			},
		),

		rejectedConnections: prometheus.NewCounter(
			prometheus.CounterOpts{
				Name: "memorydb_rejected_connections_total",
				Help: "Total de conexões TCP rejeitadas pelo limite configurado.",
			},
		),

		inFlightRequests: prometheus.NewGauge(
			prometheus.GaugeOpts{
				Name: "memorydb_in_flight_requests",
				Help: "Quantidade atual de requests em processamento.",
			},
		),

		processingMemoryReserved: prometheus.NewGauge(
			prometheus.GaugeOpts{
				Name: "memorydb_processing_memory_reserved_bytes",
				Help: "Memória lógica atualmente reservada para processamento.",
			},
		),

		protocolErrors: prometheus.NewCounter(
			prometheus.CounterOpts{
				Name: "memorydb_protocol_errors_total",
				Help: "Total de erros de leitura de frames e decodificação do protocolo.",
			},
		),

		storageEntries: prometheus.NewGauge(
			prometheus.GaugeOpts{
				Name: "memorydb_storage_entries",
				Help: "Quantidade atual de entradas no storage.",
			},
		),

		storageMemoryUsed: prometheus.NewGauge(
			prometheus.GaugeOpts{
				Name: "memorydb_storage_memory_used_bytes",
				Help: "Memória lógica atualmente utilizada pelo storage.",
			},
		),

		idempotencyEntries: prometheus.NewGauge(
			prometheus.GaugeOpts{
				Name: "memorydb_idempotency_entries",
				Help: "Quantidade atual de entradas no executor de idempotência.",
			},
		),

		idempotencyMemoryUsed: prometheus.NewGauge(
			prometheus.GaugeOpts{
				Name: "memorydb_idempotency_memory_used_bytes",
				Help: "Memória lógica atualmente utilizada pelo executor de idempotência.",
			},
		),
	}

	registry.MustRegister(
		collectors.NewGoCollector(),
		collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}),
		m.requestsReceived,
		m.requestsCompleted,
		m.requestDuration,
		m.activeConnections,
		m.rejectedConnections,
		m.inFlightRequests,
		m.processingMemoryReserved,
		m.protocolErrors,
		m.storageEntries,
		m.storageMemoryUsed,
		m.idempotencyEntries,
		m.idempotencyMemoryUsed,
	)

	return m
}

// HTTPHandler retorna o handler HTTP que expõe as métricas Prometheus.
func (m *Metrics) HTTPHandler() http.Handler {
	return promhttp.HandlerFor(
		m.registry,
		promhttp.HandlerOpts{},
	)
}

// RequestReceived registra uma request recebida.
func (m *Metrics) RequestReceived(operation string) {
	m.requestsReceived.WithLabelValues(normalizeOperation(operation)).Inc()
}

// RequestDuration registra a duração do processamento de uma request.
func (m *Metrics) RequestDuration(operation string, duration time.Duration) {
	m.requestDuration.
		WithLabelValues(normalizeOperation(operation)).
		Observe(duration.Seconds())
}

// RequestCompleted registra uma request cuja resposta foi transmitida.
func (m *Metrics) RequestCompleted(operation, result string) {
	m.requestsCompleted.
		WithLabelValues(
			normalizeOperation(operation),
			normalizeResult(result),
		).
		Inc()
}

// ProtocolError registra um erro de leitura ou decodificação do protocolo.
func (m *Metrics) ProtocolError() {
	m.protocolErrors.Inc()
}

// AddActiveConnections atualiza incrementalmente as conexões TCP ativas.
func (m *Metrics) AddActiveConnections(delta int) {
	m.activeConnections.Add(float64(delta))
}

// RejectedConnection registra uma conexão TCP rejeitada.
func (m *Metrics) RejectedConnection() {
	m.rejectedConnections.Inc()
}

// AddInFlightRequests atualiza incrementalmente as requests em processamento.
func (m *Metrics) AddInFlightRequests(delta int) {
	m.inFlightRequests.Add(float64(delta))
}

// AddProcessingMemoryReserved atualiza incrementalmente a memória lógica reservada.
func (m *Metrics) AddProcessingMemoryReserved(delta int64) {
	m.processingMemoryReserved.Add(float64(delta))
}

// SetStorageStats atualiza as métricas do storage.
func (m *Metrics) SetStorageStats(entries, memoryUsedBytes int64) {
	m.storageEntries.Set(float64(entries))
	m.storageMemoryUsed.Set(float64(memoryUsedBytes))
}

// SetIdempotencyStats atualiza as métricas de idempotência.
func (m *Metrics) SetIdempotencyStats(entries, memoryUsedBytes int64) {
	m.idempotencyEntries.Set(float64(entries))
	m.idempotencyMemoryUsed.Set(float64(memoryUsedBytes))
}

func normalizeOperation(operation string) string {
	switch strings.ToUpper(strings.TrimSpace(operation)) {
	case OperationPing:
		return OperationPing
	case OperationGet:
		return OperationGet
	case OperationSet:
		return OperationSet
	case OperationDelete:
		return OperationDelete
	default:
		return OperationUnknown
	}
}

func normalizeResult(result string) string {
	switch strings.ToLower(strings.TrimSpace(result)) {
	case ResultSuccess:
		return ResultSuccess
	default:
		return ResultError
	}
}
