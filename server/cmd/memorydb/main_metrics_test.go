package main

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	serverconfig "github.com/pescador95/memorydb/server/internal/config"
)

func TestRunWithMetricsServerAndGracefulShutdown(t *testing.T) {
	config := validServerConfig("127.0.0.1:0")
	config.HealthAddress = "127.0.0.1:0"
	config.MetricsAddress = "127.0.0.1:0"

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	type listenerResult struct {
		address  string
		listener net.Listener
	}

	listeners := make(chan listenerResult, 3)
	var listenMu sync.Mutex
	listenCount := 0

	done := make(chan error, 1)

	go func() {
		done <- runWith(
			func() (serverconfig.Config, error) {
				return config, nil
			},
			func(network, address string) (net.Listener, error) {
				listener, err := net.Listen(network, address)
				if err != nil {
					return nil, err
				}

				listenMu.Lock()
				listenCount++
				listenMu.Unlock()

				listeners <- listenerResult{
					address:  address,
					listener: listener,
				}

				return listener, nil
			},
			func(
				parent context.Context,
				signals ...os.Signal,
			) (context.Context, context.CancelFunc) {
				return ctx, func() {}
			},
		)
	}()

	var (
		tcpAddress     string
		metricsAddress string
	)

	for i := range 3 {
		select {
		case result := <-listeners:
			switch i {
			case 0:
				tcpAddress = result.listener.Addr().String()
			case 2:
				metricsAddress = result.listener.Addr().String()
			}
		case err := <-done:
			t.Fatalf("runWith terminou antes de criar os três listeners: %v", err)
		case <-time.After(3 * time.Second):
			t.Fatal("timeout aguardando criação dos três listeners")
		}
	}

	if listenCount != 3 {
		t.Fatalf("listen foi chamado %d vezes; esperado 3", listenCount)
	}

	// Confirma que o servidor TCP foi iniciado.
	conn, err := net.DialTimeout("tcp", tcpAddress, time.Second)
	if err != nil {
		t.Fatalf("conectar ao servidor TCP: %v", err)
	}
	_ = conn.Close()

	client := &http.Client{
		Timeout: time.Second,
	}

	var response *http.Response
	url := fmt.Sprintf("http://%s/metrics", metricsAddress)

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		response, err = client.Get(url)
		if err == nil {
			break
		}

		time.Sleep(10 * time.Millisecond)
	}

	if err != nil {
		t.Fatalf("GET /metrics: %v", err)
	}

	if response.StatusCode != http.StatusOK {
		_ = response.Body.Close()
		t.Fatalf(
			"status de /metrics = %d; esperado %d",
			response.StatusCode,
			http.StatusOK,
		)
	}

	body, err := io.ReadAll(response.Body)
	_ = response.Body.Close()
	if err != nil {
		t.Fatalf("failed to read metrics response: %v", err)
	}

	if !strings.Contains(string(body), "memorydb_storage_entries") {
		t.Fatalf("expected storage metric in response, got: %s", string(body))
	}
	if !strings.Contains(string(body), "\ngo_goroutines ") {
		t.Fatal("expected Go runtime metric in response")
	}

	cancel()

	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("runWith retornou erro durante shutdown: %v", err)
		}
	case <-time.After(4 * time.Second):
		t.Fatal("timeout aguardando encerramento dos três servidores")
	}
}
