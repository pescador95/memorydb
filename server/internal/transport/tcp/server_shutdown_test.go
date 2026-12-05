package tcp

import (
	"context"
	"errors"
	"net"
	"sync"
	"testing"
	"time"

	"github.com/pescador95/memorydb/server/internal/engine"
	"github.com/pescador95/memorydb/server/internal/idempotency"
	"github.com/pescador95/memorydb/server/internal/protocol"
	memorystorage "github.com/pescador95/memorydb/storage/go"
	transporttcp "github.com/pescador95/memorydb/transport/tcp/go"
)

type shutdownBlockingCodec struct {
	decodeStarted chan struct{}
	releaseDecode chan struct{}
	releaseOnce   sync.Once
}

func newShutdownBlockingCodec() *shutdownBlockingCodec {
	return &shutdownBlockingCodec{
		decodeStarted: make(chan struct{}),
		releaseDecode: make(chan struct{}),
	}
}

func (c *shutdownBlockingCodec) EncodeRequest(*protocol.Request) ([]byte, error) {
	return []byte{1}, nil
}

func (c *shutdownBlockingCodec) DecodeRequest([]byte) (*protocol.Request, error) {
	close(c.decodeStarted)
	<-c.releaseDecode

	return &protocol.Request{
		RequestID: 1,
		Command:   &protocol.PingCommand{},
	}, nil
}

func (c *shutdownBlockingCodec) EncodeResponse(*protocol.Response) ([]byte, error) {
	return []byte{1}, nil
}

func (c *shutdownBlockingCodec) DecodeResponse([]byte) (*protocol.Response, error) {
	return nil, nil
}

func (c *shutdownBlockingCodec) release() {
	c.releaseOnce.Do(func() {
		close(c.releaseDecode)
	})
}

func newShutdownTestServer(
	t *testing.T,
	messageCodec *shutdownBlockingCodec,
) (*Server, net.Listener) {
	t.Helper()

	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("Listen() error = %v", err)
	}

	executor, err := idempotency.NewExecutor(&idempotency.Config{})
	if err != nil {
		_ = listener.Close()
		t.Fatalf("NewExecutor() error = %v", err)
	}

	handler, err := NewHandler(
		engine.New(memorystorage.New()),
		messageCodec,
		executor,
	)
	if err != nil {
		_ = listener.Close()
		t.Fatalf("NewHandler() error = %v", err)
	}

	server, err := NewServer(listener, handler)
	if err != nil {
		_ = listener.Close()
		t.Fatalf("NewServer() error = %v", err)
	}

	return server, listener
}

func TestServerShutdownWaitsForActiveRequestToComplete(t *testing.T) {
	messageCodec := newShutdownBlockingCodec()
	defer messageCodec.release()

	server, listener := newShutdownTestServer(t, messageCodec)

	serveDone := make(chan error, 1)
	go func() {
		serveDone <- server.Serve()
	}()

	client, err := net.Dial("tcp", listener.Addr().String())
	if err != nil {
		t.Fatalf("Dial() error = %v", err)
	}
	defer client.Close()

	clientConnection, err := transporttcp.NewConnection(client)
	if err != nil {
		t.Fatalf("NewConnection() error = %v", err)
	}

	waitForActiveConnections(t, server, 1)

	if err := transporttcp.WriteFrame(client, []byte{1}); err != nil {
		t.Fatalf("WriteFrame() error = %v", err)
	}

	select {
	case <-messageCodec.decodeStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("Handler did not start decoding the request")
	}

	shutdownCtx, cancelShutdown := context.WithTimeout(
		context.Background(),
		2*time.Second,
	)
	defer cancelShutdown()

	shutdownDone := make(chan error, 1)
	go func() {
		shutdownDone <- server.Shutdown(shutdownCtx)
	}()

	// Aguarda a transição para Stopping. A conexão ativa deve continuar
	// registrada enquanto a operação estiver bloqueada.
	deadline := time.Now().Add(time.Second)

	for server.Ready() {
		if time.Now().After(deadline) {
			t.Fatal("Server did not leave the ready state during shutdown")
		}

		time.Sleep(time.Millisecond)
	}

	select {
	case err := <-shutdownDone:
		t.Fatalf(
			"Shutdown() returned before the active request completed: %v",
			err,
		)
	default:
	}

	waitForActiveConnections(t, server, 1)

	// Permite que a decodificação, execução e escrita da resposta terminem.
	messageCodec.release()

	if err := client.SetReadDeadline(time.Now().Add(time.Second)); err != nil {
		t.Fatalf("SetReadDeadline() error = %v", err)
	}

	response, err := clientConnection.ReadFrame()
	if err != nil {
		t.Fatalf("ReadFrame() error = %v", err)
	}

	if len(response) != 1 || response[0] != 1 {
		t.Fatalf("response payload = %v, want [1]", response)
	}

	// O handler mantém conexões persistentes. Fechar o cliente após receber
	// a resposta permite que o handler observe EOF e termine naturalmente.
	if err := clientConnection.Close(); err != nil {
		t.Fatalf("Close() error = %v", err)
	}

	select {
	case err := <-shutdownDone:
		if err != nil {
			t.Fatalf("Shutdown() error = %v, want nil", err)
		}

	case <-time.After(2 * time.Second):
		t.Fatal("Shutdown() did not return after the active request completed")
	}

	select {
	case err := <-serveDone:
		if err != nil {
			t.Fatalf("Serve() error = %v, want nil", err)
		}

	case <-time.After(time.Second):
		t.Fatal("Serve() did not terminate after graceful shutdown")
	}

	waitForActiveConnections(t, server, 0)
}

func TestServerShutdownReturnsAfterDeadlineWhenHandlerIsBlocked(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("Listen() error = %v", err)
	}

	messageCodec := newShutdownBlockingCodec()

	executor, err := idempotency.NewExecutor(&idempotency.Config{})
	if err != nil {
		_ = listener.Close()
		t.Fatalf("NewExecutor() error = %v", err)
	}

	handler, err := NewHandler(
		engine.New(memorystorage.New()),
		messageCodec,
		executor,
	)
	if err != nil {
		_ = listener.Close()
		t.Fatalf("NewHandler() error = %v", err)
	}

	server, err := NewServer(listener, handler)
	if err != nil {
		_ = listener.Close()
		t.Fatalf("NewServer() error = %v", err)
	}

	// Garante que o teste sempre libere o codec, inclusive em caso de falha.
	defer messageCodec.release()

	serveDone := make(chan error, 1)
	go func() {
		serveDone <- server.Serve()
	}()

	client, err := net.Dial("tcp", listener.Addr().String())
	if err != nil {
		t.Fatalf("Dial() error = %v", err)
	}
	defer client.Close()

	waitForActiveConnections(t, server, 1)

	if err := transporttcp.WriteFrame(client, []byte{1}); err != nil {
		t.Fatalf("WriteFrame() error = %v", err)
	}

	select {
	case <-messageCodec.decodeStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("Handler did not start decoding the request")
	}

	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()

	shutdownDone := make(chan error, 1)
	go func() {
		shutdownDone <- server.Shutdown(ctx)
	}()

	select {
	case err := <-shutdownDone:
		if !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf(
				"Shutdown() error = %v, want context deadline exceeded",
				err,
			)
		}

	case <-time.After(time.Second):
		t.Fatal("Shutdown() did not return after its context expired")
	}

	// O Handler continua bloqueado mesmo depois de a conexão ser fechada.
	// Liberamos o codec para permitir que a goroutine termine naturalmente.
	messageCodec.release()

	waitForActiveConnections(t, server, 0)

	select {
	case err := <-serveDone:
		if err != nil {
			t.Fatalf("Serve() error = %v, want nil", err)
		}

	case <-time.After(time.Second):
		t.Fatal("Serve() did not terminate after shutdown")
	}

	// Com todas as conexões encerradas, uma nova chamada deve retornar
	// normalmente, mesmo que a chamada anterior tenha expirado.
	ctx2, cancel2 := context.WithTimeout(context.Background(), time.Second)
	defer cancel2()

	if err := server.Shutdown(ctx2); err != nil {
		t.Fatalf("second Shutdown() error = %v, want nil", err)
	}
}
