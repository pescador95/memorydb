package main

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	serverconfig "github.com/pescador95/memorydb/server/internal/config"
	collectortrace "go.opentelemetry.io/proto/otlp/collector/trace/v1"
	"google.golang.org/protobuf/proto"
)

func TestTracingExportsOTLPOnShutdown(t *testing.T) {
	received := make(chan *collectortrace.ExportTraceServiceRequest, 1)
	receiver := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/v1/traces" ||
			r.Header.Get("Content-Type") != "application/x-protobuf" {
			t.Errorf("unexpected OTLP request: %s %s (%s)", r.Method, r.URL.Path, r.Header.Get("Content-Type"))
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		body, err := io.ReadAll(r.Body)
		if err != nil {
			t.Errorf("read OTLP request: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		request := new(collectortrace.ExportTraceServiceRequest)
		if err := proto.Unmarshal(body, request); err != nil {
			t.Errorf("decode OTLP request: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		select {
		case received <- request:
		default:
			t.Error("unexpected extra export")
		}
		w.Header().Set("Content-Type", "application/x-protobuf")
	}))
	defer receiver.Close()

	provider, err := newTraceProvider(serverconfig.Config{TraceOTLPEndpoint: receiver.URL})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	_, span := provider.Tracer("test").Start(ctx, "memorydb.request")
	span.End()
	if err := provider.Shutdown(ctx); err != nil {
		t.Fatal(err)
	}

	select {
	case request := <-received:
		resources := request.GetResourceSpans()
		if len(resources) != 1 {
			t.Fatalf("got %d resource groups, want 1", len(resources))
		}
		scopes := resources[0].GetScopeSpans()
		if len(scopes) != 1 || len(scopes[0].GetSpans()) != 1 ||
			scopes[0].GetSpans()[0].GetName() != "memorydb.request" {
			t.Fatalf("unexpected exported spans: %v", scopes)
		}
	default:
		t.Fatal("no trace reached the OTLP receiver")
	}
}

func TestTraceProviderRejectsInvalidOTLPEndpoint(t *testing.T) {
	for _, endpoint := range []string{"localhost:4318", "ftp://collector/v1/traces", "https://"} {
		if _, err := newTraceProvider(serverconfig.Config{TraceOTLPEndpoint: endpoint}); err == nil {
			t.Errorf("expected invalid endpoint %q to be rejected", endpoint)
		}
	}
}
