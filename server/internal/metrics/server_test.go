package metrics

import (
	"context"
	"errors"
	"net"
	"net/http"
	"testing"
	"time"
)

func TestNewServerRejectsNilListener(t *testing.T) {
	_, err := NewServer(nil, New())
	if !errors.Is(err, ErrNilListener) {
		t.Fatalf("error = %v, want %v", err, ErrNilListener)
	}
}

func TestNewServerRejectsNilMetrics(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer listener.Close()

	_, err = NewServer(listener, nil)
	if !errors.Is(err, ErrNilMetrics) {
		t.Fatalf("error = %v, want %v", err, ErrNilMetrics)
	}
}

func TestServerServesMetricsAndShutsDown(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}

	server, err := NewServer(listener, New())
	if err != nil {
		t.Fatalf("NewServer(): %v", err)
	}

	serveResult := make(chan error, 1)
	go func() {
		serveResult <- server.Serve()
	}()

	client := &http.Client{
		Timeout: time.Second,
	}

	url := "http://" + listener.Addr().String() + "/metrics"

	var response *http.Response

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		response, err = client.Get(url)
		if err == nil {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}

	if err != nil {
		_ = server.Close()
		t.Fatalf("GET /metrics: %v", err)
	}

	if response.StatusCode != http.StatusOK {
		_ = response.Body.Close()
		t.Fatalf("status = %d, want %d", response.StatusCode, http.StatusOK)
	}
	_ = response.Body.Close()

	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()

	if err := server.Shutdown(ctx); err != nil {
		t.Fatalf("Shutdown(): %v", err)
	}

	select {
	case err := <-serveResult:
		if err != nil {
			t.Fatalf("Serve() = %v, want nil", err)
		}
	case <-time.After(time.Second):
		t.Fatal("Serve() did not return after shutdown")
	}
}

func TestServerShutdownRejectsNilContext(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer listener.Close()

	server, err := NewServer(listener, New())
	if err != nil {
		t.Fatalf("NewServer(): %v", err)
	}

	if err := server.Shutdown(nil); err == nil {
		t.Fatal("Shutdown(nil) expected error")
	}
}
