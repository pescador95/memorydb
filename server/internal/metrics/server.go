package metrics

import (
	"context"
	"errors"
	"net"
	"net/http"
	"time"
)

var (
	ErrNilListener = errors.New("metrics listener is nil")
	ErrNilMetrics  = errors.New("metrics instance is nil")
)

const defaultReadHeaderTimeout = 5 * time.Second

// Server expõe as métricas Prometheus por HTTP.
type Server struct {
	listener net.Listener
	server   *http.Server
}

// NewServer cria um servidor HTTP para exposição das métricas.
func NewServer(listener net.Listener, metrics *Metrics) (*Server, error) {
	if listener == nil {
		return nil, ErrNilListener
	}

	if metrics == nil {
		return nil, ErrNilMetrics
	}

	mux := http.NewServeMux()
	mux.Handle("/metrics", metrics.HTTPHandler())

	return &Server{
		listener: listener,
		server: &http.Server{
			Handler:           mux,
			ReadHeaderTimeout: defaultReadHeaderTimeout,
		},
	}, nil
}

// Serve inicia o servidor HTTP.
func (s *Server) Serve() error {
	err := s.server.Serve(s.listener)
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}

	return err
}

// Shutdown encerra o servidor HTTP respeitando o contexto recebido.
func (s *Server) Shutdown(ctx context.Context) error {
	if ctx == nil {
		return errors.New("metrics shutdown context is nil")
	}

	return s.server.Shutdown(ctx)
}

// Close força o encerramento do servidor HTTP.
func (s *Server) Close() error {
	return s.server.Close()
}
