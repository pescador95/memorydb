package tcp

import (
	"context"
	"net"
	"testing"
	"time"

	"github.com/pescador95/memorydb/server/internal/codec/protobuf"
	"github.com/pescador95/memorydb/server/internal/protocol"
	transporttcp "github.com/pescador95/memorydb/transport/tcp/go"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/codes"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/sdk/trace/tracetest"
)

func TestHandlerTracesEachProcessedFrame(t *testing.T) {
	recorder := tracetest.NewSpanRecorder()
	provider := sdktrace.NewTracerProvider(sdktrace.WithSpanProcessor(recorder))
	t.Cleanup(func() { _ = provider.Shutdown(context.Background()) })
	messageCodec := protobuf.New()
	handler, err := NewHandlerWithConfig(
		newTestEngine(), messageCodec, newTestIdempotencyExecutor(t),
		HandlerConfig{
			ReadTimeout: time.Second, WriteTimeout: time.Second,
			Tracer: provider.Tracer("test"),
		},
	)
	if err != nil {
		t.Fatal(err)
	}

	serverSocket, clientSocket := net.Pipe()
	defer serverSocket.Close()
	defer clientSocket.Close()
	if err := clientSocket.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
		t.Fatal(err)
	}
	client, err := transporttcp.NewConnection(clientSocket)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- handler.Handle(serverSocket) }()

	payload, err := messageCodec.EncodeRequest(&protocol.Request{
		RequestID: 1, Command: &protocol.PingCommand{},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := client.WriteFrame(payload); err != nil {
		t.Fatal(err)
	}
	if _, err := client.ReadFrame(); err != nil {
		t.Fatal(err)
	}
	if err := client.WriteFrame([]byte{0xff}); err != nil {
		t.Fatal(err)
	}
	if err := <-done; err == nil {
		t.Fatal("expected malformed request to close the handler with an error")
	}

	spans := recorder.Ended()
	if len(spans) != 2 {
		t.Fatalf("ended spans = %d, want 2", len(spans))
	}
	for i, want := range []struct {
		operation, outcome string
		status             codes.Code
	}{
		{"PING", "success", codes.Unset},
		{"UNKNOWN", "error", codes.Error},
	} {
		span := spans[i]
		attributes := attribute.NewSet(span.Attributes()...)
		operation, _ := attributes.Value("memorydb.operation")
		outcome, _ := attributes.Value("memorydb.outcome")
		if span.Name() != "memorydb.request" || operation.AsString() != want.operation ||
			outcome.AsString() != want.outcome || span.Status().Code != want.status ||
			attributes.Len() != 2 {
			t.Errorf("span %d: name=%q attributes=%v status=%v", i, span.Name(), span.Attributes(), span.Status())
		}
	}
}
