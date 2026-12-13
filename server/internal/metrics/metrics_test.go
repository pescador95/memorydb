package metrics

import (
	"net/http"
	"net/http/httptest"
	"runtime"
	"strings"
	"testing"
	"time"
)

func scrapeMetrics(t *testing.T, m *Metrics) string {
	t.Helper()

	response := httptest.NewRecorder()
	m.HTTPHandler().ServeHTTP(
		response,
		httptest.NewRequest(http.MethodGet, "/metrics", nil),
	)

	if response.Code != http.StatusOK {
		t.Fatalf("HTTP status = %d, want %d", response.Code, http.StatusOK)
	}

	return response.Body.String()
}

func TestMetricsExposeGoRuntime(t *testing.T) {
	body := scrapeMetrics(t, New())
	for _, family := range []string{
		"go_goroutines",
		"go_memstats_alloc_bytes",
		"go_memstats_heap_alloc_bytes",
		"go_memstats_heap_sys_bytes",
		"go_memstats_alloc_bytes_total",
		"go_gc_duration_seconds_count",
		"go_gc_duration_seconds_sum",
	} {
		if !strings.Contains(body, "\n"+family+" ") {
			t.Errorf("missing sample for %s", family)
		}
	}
}

func TestMetricsExposeProcessCPUAndResidentMemory(t *testing.T) {
	if runtime.GOOS != "linux" && runtime.GOOS != "windows" {
		t.Skip("process metrics are verified on Linux and Windows")
	}

	body := scrapeMetrics(t, New())
	for _, metric := range []string{"process_cpu_seconds_total", "process_resident_memory_bytes"} {
		if !strings.Contains(body, "\n"+metric+" ") {
			t.Errorf("missing process sample for %s", metric)
		}
	}
}

func TestMetricsExposeRegisteredMetrics(t *testing.T) {
	m := New()

	m.RequestReceived(OperationPing)
	m.RequestDuration(OperationPing, 10*time.Millisecond)
	m.RequestCompleted(OperationPing, ResultSuccess)
	m.ProtocolError()

	m.AddActiveConnections(3)
	m.RejectedConnection()
	m.AddInFlightRequests(2)
	m.AddProcessingMemoryReserved(4096)

	m.SetStorageStats(10, 2048)
	m.SetIdempotencyStats(5, 1024)

	body := scrapeMetrics(t, m)

	expectedMetrics := []string{
		"memorydb_requests_received_total",
		"memorydb_requests_completed_total",
		"memorydb_request_duration_seconds",
		"memorydb_active_connections",
		"memorydb_rejected_connections_total",
		"memorydb_in_flight_requests",
		"memorydb_processing_memory_reserved_bytes",
		"memorydb_protocol_errors_total",
		"memorydb_storage_entries",
		"memorydb_storage_memory_used_bytes",
		"memorydb_idempotency_entries",
		"memorydb_idempotency_memory_used_bytes",
	}

	for _, name := range expectedMetrics {
		if !strings.Contains(body, name) {
			t.Errorf("metrics output does not contain %q", name)
		}
	}

	expectedValues := []string{
		`memorydb_requests_received_total{operation="PING"} 1`,
		`memorydb_requests_completed_total{operation="PING",result="success"} 1`,
		`memorydb_request_duration_seconds_count{operation="PING"} 1`,
		`memorydb_active_connections 3`,
		`memorydb_rejected_connections_total 1`,
		`memorydb_in_flight_requests 2`,
		`memorydb_processing_memory_reserved_bytes 4096`,
		`memorydb_protocol_errors_total 1`,
		`memorydb_storage_entries 10`,
		`memorydb_storage_memory_used_bytes 2048`,
		`memorydb_idempotency_entries 5`,
		`memorydb_idempotency_memory_used_bytes 1024`,
	}

	for _, expected := range expectedValues {
		if !strings.Contains(body, expected) {
			t.Errorf("metrics output does not contain %q", expected)
		}
	}
}

func TestMetricsApplyConnectionDeltas(t *testing.T) {
	m := New()

	m.AddActiveConnections(3)
	m.AddActiveConnections(-1)

	body := scrapeMetrics(t, m)

	if !strings.Contains(body, "memorydb_active_connections 2") {
		t.Fatal("expected active connections gauge to equal 2")
	}
}

func TestMetricsApplyInFlightRequestDeltas(t *testing.T) {
	m := New()

	m.AddInFlightRequests(3)
	m.AddInFlightRequests(-2)

	body := scrapeMetrics(t, m)

	if !strings.Contains(body, "memorydb_in_flight_requests 1") {
		t.Fatal("expected in-flight requests gauge to equal 1")
	}
}

func TestMetricsApplyProcessingMemoryDeltas(t *testing.T) {
	m := New()

	m.AddProcessingMemoryReserved(4096)
	m.AddProcessingMemoryReserved(-1024)

	body := scrapeMetrics(t, m)

	if !strings.Contains(body, "memorydb_processing_memory_reserved_bytes 3072") {
		t.Fatal("expected processing memory gauge to equal 3072")
	}
}

func TestMetricsRecordDurationWithoutCompletion(t *testing.T) {
	m := New()

	m.RequestReceived(OperationGet)
	m.RequestDuration(OperationGet, 25*time.Millisecond)

	body := scrapeMetrics(t, m)

	if !strings.Contains(body, `memorydb_request_duration_seconds_count{operation="GET"} 1`) {
		t.Fatal("expected request duration to be recorded")
	}

	if strings.Contains(body, `memorydb_requests_completed_total{operation="GET"`) {
		t.Fatal("request without transmitted response must not be completed")
	}
}

func TestMetricsNormalizeOperationLabels(t *testing.T) {
	m := New()

	m.RequestReceived(" ping ")
	m.RequestReceived("invalid-command")

	body := scrapeMetrics(t, m)

	if !strings.Contains(body, `operation="PING"`) {
		t.Error("expected normalized PING operation")
	}

	if !strings.Contains(body, `operation="UNKNOWN"`) {
		t.Error("expected UNKNOWN operation for unsupported command")
	}

	if strings.Contains(body, `operation="invalid-command"`) {
		t.Error("unsupported operation must not become a metric label")
	}
}

func TestMetricsNormalizeResultLabels(t *testing.T) {
	m := New()

	m.RequestCompleted(OperationGet, "SUCCESS")
	m.RequestCompleted(OperationGet, "unexpected-result")

	body := scrapeMetrics(t, m)

	if !strings.Contains(body, `result="success"`) {
		t.Error("expected normalized success result")
	}

	if !strings.Contains(body, `result="error"`) {
		t.Error("unexpected results must be normalized to error")
	}

	if strings.Contains(body, `result="unexpected-result"`) {
		t.Error("unexpected result must not become a metric label")
	}
}

func TestMetricsRegistryIsIndependent(t *testing.T) {
	first := New()
	second := New()

	first.RequestReceived(OperationPing)

	body := scrapeMetrics(t, second)

	if strings.Contains(body, "memorydb_requests_received_total") {
		t.Fatal("second registry unexpectedly contains metrics from first registry")
	}
}

func TestMetricsHTTPHandlerUsesPrometheusContentType(t *testing.T) {
	m := New()

	response := httptest.NewRecorder()
	m.HTTPHandler().ServeHTTP(
		response,
		httptest.NewRequest(http.MethodGet, "/metrics", nil),
	)

	contentType := response.Header().Get("Content-Type")

	if !strings.Contains(contentType, "text/plain") {
		t.Errorf("Content-Type = %q, want Prometheus text exposition format", contentType)
	}
}

func TestNormalizeOperation(t *testing.T) {
	tests := []struct {
		input string
		want  string
	}{
		{input: "PING", want: OperationPing},
		{input: " ping ", want: OperationPing},
		{input: "GET", want: OperationGet},
		{input: "SET", want: OperationSet},
		{input: "DELETE", want: OperationDelete},
		{input: "INVALID", want: OperationUnknown},
		{input: "", want: OperationUnknown},
	}

	for _, tt := range tests {
		t.Run(tt.input, func(t *testing.T) {
			if got := normalizeOperation(tt.input); got != tt.want {
				t.Errorf("normalizeOperation(%q) = %q, want %q", tt.input, got, tt.want)
			}
		})
	}
}

func TestNormalizeResult(t *testing.T) {
	tests := []struct {
		input string
		want  string
	}{
		{input: "success", want: ResultSuccess},
		{input: " SUCCESS ", want: ResultSuccess},
		{input: "error", want: ResultError},
		{input: "unexpected", want: ResultError},
		{input: "", want: ResultError},
	}

	for _, tt := range tests {
		t.Run(tt.input, func(t *testing.T) {
			if got := normalizeResult(tt.input); got != tt.want {
				t.Errorf("normalizeResult(%q) = %q, want %q", got, tt.want, tt.want)
			}
		})
	}
}
