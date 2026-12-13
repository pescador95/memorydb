package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/pescador95/memorydb/server/internal/codec/protobuf"
	serverconfig "github.com/pescador95/memorydb/server/internal/config"
	"github.com/pescador95/memorydb/server/internal/engine"
	"github.com/pescador95/memorydb/server/internal/health"
	"github.com/pescador95/memorydb/server/internal/idempotency"
	"github.com/pescador95/memorydb/server/internal/logging"
	servermetrics "github.com/pescador95/memorydb/server/internal/metrics"
	"github.com/pescador95/memorydb/server/internal/transport/tcp"
	memorystorage "github.com/pescador95/memorydb/storage/go"
	"go.opentelemetry.io/otel/trace"
)

const defaultMetricsCollectionInterval = 5 * time.Second

var errServerStoppedUnexpectedly = errors.New("server stopped unexpectedly")

type serveResult struct {
	name string
	err  error
}

// main inicia a aplicação MemoryDB.
func main() {
	if err := run(); err != nil {
		os.Exit(1)
	}
}

// run configura as dependências e inicia os servidores.
func run() error {
	return runWith(
		serverconfig.Load,
		net.Listen,
		signal.NotifyContext,
	)
}

// runWith inicializa os servidores usando dependências externas injetáveis.
func runWith(
	loadConfig func() (serverconfig.Config, error),
	listen func(network, address string) (net.Listener, error),
	notifyContext func(
		parent context.Context,
		signals ...os.Signal,
	) (context.Context, context.CancelFunc),
) error {
	return runWithOutput(loadConfig, listen, notifyContext, os.Stdout)
}

// runWithOutput permite injetar a saída do logger para testes.
func runWithOutput(
	loadConfig func() (serverconfig.Config, error),
	listen func(network, address string) (net.Listener, error),
	notifyContext func(
		parent context.Context,
		signals ...os.Signal,
	) (context.Context, context.CancelFunc),
	output io.Writer,
) (runErr error) {
	logger := logging.NewJSONLogger(output, slog.LevelInfo)

	defer func() {
		if runErr != nil {
			logger.Error(
				"MemoryDB startup or runtime failed",
				"error", runErr,
			)
		}
	}()

	config, err := loadConfig()
	if err != nil {
		return fmt.Errorf("load server configuration: %w", err)
	}

	logger = logging.NewJSONLogger(output, config.LogLevel)

	if err := config.Resources.Validate(); err != nil {
		return fmt.Errorf("validate resource configuration: %w", err)
	}

	if err := validateProtocolFrameLimits(config.Resources); err != nil {
		return fmt.Errorf("validate protocol frame limits: %w", err)
	}

	logger.Info(
		"Resource configuration loaded",
		"resource_profile", config.Resources.Profile,
		"process_memory_budget_bytes", config.Resources.ProcessMemoryBudget,
		"cpu_capacity_millicores", config.Resources.CPUCapacity,
		"storage_max_entries", config.Resources.Storage.MaxEntries,
		"storage_memory_budget_bytes", config.Resources.Storage.MemoryBudget,
		"idempotency_max_entries", config.Resources.Idempotency.MaxEntries,
		"idempotency_memory_budget_bytes", config.Resources.Idempotency.MemoryBudget,
		"max_connections", config.Resources.Network.MaxConnections,
		"max_in_flight_requests", config.Resources.Network.MaxInFlightRequests,
		"max_frame_payload_size_bytes", config.Resources.Network.MaxFramePayloadSize,
		"processing_memory_budget_bytes", config.Resources.Processing.MemoryBudget,
		"runtime_memory_budget_bytes", config.Resources.Runtime.MemoryBudget,
	)

	storage, err := memorystorage.NewWithConfig(memorystorage.Config{
		MaxEntries:   config.Resources.Storage.MaxEntries,
		MemoryBudget: config.Resources.Storage.MemoryBudget,
		MaxKeySize:   config.Resources.Storage.MaxKeySize,
		MaxValueSize: config.Resources.Storage.MaxValueSize,
	})
	if err != nil {
		return fmt.Errorf("create storage: %w", err)
	}

	idempotencyCapacity, err := resourceEntriesToInt(
		config.Resources.Idempotency.MaxEntries,
	)
	if err != nil {
		return fmt.Errorf("configure idempotency executor: %w", err)
	}

	idempotencyConfig := idempotency.Config{
		Retention:    config.Resources.Idempotency.Retention,
		Capacity:     idempotencyCapacity,
		MemoryBudget: config.Resources.Idempotency.MemoryBudget,
	}

	executor, err := idempotency.NewExecutor(&idempotencyConfig)
	if err != nil {
		return fmt.Errorf("create idempotency executor: %w", err)
	}

	var (
		metricSet *servermetrics.Metrics
		collector *servermetrics.Collector
	)

	var handlerObserver tcp.HandlerObserver
	var serverObserver tcp.ServerObserver

	if config.MetricsAddress != "" {
		metricSet = servermetrics.New()

		collector, err = servermetrics.NewCollector(
			metricSet,
			storage,
			executor,
			defaultMetricsCollectionInterval,
		)
		if err != nil {
			return fmt.Errorf("create metrics collector: %w", err)
		}
	}

	if metricSet != nil {
		handlerObserver = metricSet
		serverObserver = metricSet
	}

	messageCodec := protobuf.New()
	commandEngine := engine.New(storage)

	var tracer trace.Tracer
	provider, err := newTraceProvider(config)
	if err != nil {
		return fmt.Errorf("configure tracing: %w", err)
	}
	if provider != nil {
		defer func() {
			ctx, cancel := context.WithTimeout(context.Background(), config.ShutdownTimeout)
			defer cancel()
			runErr = errors.Join(runErr, provider.Shutdown(ctx))
		}()
		tracer = provider.Tracer("github.com/pescador95/memorydb/server")
	}

	handler, err := tcp.NewHandlerWithConfig(
		commandEngine,
		messageCodec,
		executor,
		tcp.HandlerConfig{
			ReadTimeout:            config.ReadTimeout,
			WriteTimeout:           config.WriteTimeout,
			MaxInFlightRequests:    config.Resources.Network.MaxInFlightRequests,
			MaxFramePayloadSize:    config.Resources.Network.MaxFramePayloadSize,
			ProcessingMemoryBudget: config.Resources.Processing.MemoryBudget,
			Observer:               handlerObserver,
			Tracer:                 tracer,
		},
	)
	if err != nil {
		return fmt.Errorf("create TCP handler: %w", err)
	}

	tcpListener, err := listen("tcp", config.Address)
	if err != nil {
		return fmt.Errorf("listen on TCP address %s: %w", config.Address, err)
	}

	healthListener, err := listen("tcp", config.HealthAddress)
	if err != nil {
		return errors.Join(
			fmt.Errorf("listen on health address %s: %w", config.HealthAddress, err),
			closeListeners(tcpListener),
		)
	}

	var metricsListener net.Listener

	if config.MetricsAddress != "" {
		metricsListener, err = listen("tcp", config.MetricsAddress)
		if err != nil {
			return errors.Join(
				fmt.Errorf("listen on metrics address %s: %w", config.MetricsAddress, err),
				closeListeners(tcpListener, healthListener),
			)
		}
	}

	tcpServer, err := tcp.NewServerWithConfig(
		tcpListener,
		handler,
		tcp.ServerConfig{
			MaxConnections: config.Resources.Network.MaxConnections,
			Logger:         logger,
			Observer:       serverObserver,
		},
	)
	if err != nil {
		return errors.Join(
			fmt.Errorf("create TCP server: %w", err),
			closeListeners(tcpListener, healthListener, metricsListener),
		)
	}

	healthHandler, err := health.NewHandler(tcpServer.Ready)
	if err != nil {
		return errors.Join(
			fmt.Errorf("create health handler: %w", err),
			closeListeners(tcpListener, healthListener, metricsListener),
		)
	}

	healthServer, err := health.NewServer(healthListener, healthHandler)
	if err != nil {
		return errors.Join(
			fmt.Errorf("create health server: %w", err),
			closeListeners(tcpListener, healthListener, metricsListener),
		)
	}

	var metricsServer *servermetrics.Server

	if metricsListener != nil {
		metricsServer, err = servermetrics.NewServer(metricsListener, metricSet)
		if err != nil {
			return errors.Join(
				fmt.Errorf("create metrics server: %w", err),
				closeListeners(tcpListener, healthListener, metricsListener),
			)
		}
	}

	ctx, stop := notifyContext(
		context.Background(),
		os.Interrupt,
		syscall.SIGTERM,
	)
	defer stop()

	var (
		collectorCancel context.CancelFunc
		collectorDone   chan error
	)

	if collector != nil {
		var collectorCtx context.Context
		collectorCtx, collectorCancel = context.WithCancel(context.Background())
		collectorDone = make(chan error, 1)

		go func() {
			collectorDone <- collector.Run(collectorCtx)
		}()
	}

	serveCount := 2
	if metricsServer != nil {
		serveCount++
	}

	serveResults := make(chan serveResult, serveCount)

	go func() {
		serveResults <- serveResult{
			name: "TCP",
			err:  tcpServer.Serve(),
		}
	}()

	go func() {
		serveResults <- serveResult{
			name: "health HTTP",
			err:  healthServer.Serve(),
		}
	}()

	if metricsServer != nil {
		go func() {
			serveResults <- serveResult{
				name: "metrics HTTP",
				err:  metricsServer.Serve(),
			}
		}()
	}

	loggerFields := []any{
		"tcp_address", tcpListener.Addr().String(),
		"health_address", healthListener.Addr().String(),
	}

	if metricsListener != nil {
		loggerFields = append(
			loggerFields,
			"metrics_address",
			metricsListener.Addr().String(),
		)
	}

	logger.Info("MemoryDB servers started", loggerFields...)

	select {
	case result := <-serveResults:
		serveErr := unexpectedServeError(result)

		shutdownStarted := time.Now()
		shutdownErr := shutdownServers(
			tcpServer,
			healthServer,
			metricsServer,
			collectorCancel,
			collectorDone,
			config.ShutdownTimeout,
		)
		shutdownDuration := time.Since(shutdownStarted)

		logger.Info(
			"Shutdown attempt finished after unexpected server termination",
			"component", result.name,
			"duration", shutdownDuration,
			"shutdown_error", shutdownErr,
		)

		remainingErrors := collectServeErrors(serveResults, serveCount-1)

		return errors.Join(
			serveErr,
			wrapShutdownError(shutdownErr),
			errors.Join(remainingErrors...),
		)

	case <-ctx.Done():
		logger.Info(
			"Shutdown requested",
			"reason", "context_cancelled",
		)

		shutdownStarted := time.Now()
		shutdownErr := shutdownServers(
			tcpServer,
			healthServer,
			metricsServer,
			collectorCancel,
			collectorDone,
			config.ShutdownTimeout,
		)
		shutdownDuration := time.Since(shutdownStarted)

		serveErrors := collectServeErrors(serveResults, serveCount)

		if shutdownErr == nil && len(serveErrors) == 0 {
			logger.Info(
				"MemoryDB stopped",
				"duration", shutdownDuration,
			)
			return nil
		}

		return errors.Join(
			wrapShutdownError(shutdownErr),
			errors.Join(serveErrors...),
		)
	}
}

// shutdownServers encerra os servidores usando um único prazo global.
//
// O TCP é encerrado primeiro para interromper novas conexões e atualizar
// o readiness antes do encerramento dos servidores HTTP.
//
// O coletor é interrompido após a drenagem TCP e antes do encerramento
// dos endpoints HTTP.
func shutdownServers(
	tcpServer *tcp.Server,
	healthServer *health.Server,
	metricsServer *servermetrics.Server,
	cancelCollector context.CancelFunc,
	collectorDone <-chan error,
	timeout time.Duration,
) error {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	var shutdownErrors []error

	if err := tcpServer.Shutdown(ctx); err != nil {
		shutdownErrors = append(
			shutdownErrors,
			fmt.Errorf("shutdown TCP server: %w", err),
		)
	}

	if cancelCollector != nil {
		cancelCollector()

		select {
		case err := <-collectorDone:
			if err != nil {
				shutdownErrors = append(
					shutdownErrors,
					fmt.Errorf("stop metrics collector: %w", err),
				)
			}
		case <-ctx.Done():
			shutdownErrors = append(
				shutdownErrors,
				fmt.Errorf("stop metrics collector: %w", ctx.Err()),
			)
		}
	}

	if err := healthServer.Shutdown(ctx); err != nil {
		shutdownErrors = append(
			shutdownErrors,
			fmt.Errorf("shutdown health server: %w", err),
		)

		if closeErr := healthServer.Close(); closeErr != nil {
			shutdownErrors = append(
				shutdownErrors,
				fmt.Errorf("force close health server: %w", closeErr),
			)
		}
	}

	if metricsServer != nil {
		if err := metricsServer.Shutdown(ctx); err != nil {
			shutdownErrors = append(
				shutdownErrors,
				fmt.Errorf("shutdown metrics server: %w", err),
			)

			if closeErr := metricsServer.Close(); closeErr != nil {
				shutdownErrors = append(
					shutdownErrors,
					fmt.Errorf("force close metrics server: %w", closeErr),
				)
			}
		}
	}

	return errors.Join(shutdownErrors...)
}

// unexpectedServeError converte o retorno de Serve em erro quando o servidor
// termina antes de um encerramento solicitado.
func unexpectedServeError(result serveResult) error {
	if result.err == nil {
		return fmt.Errorf(
			"%s serve: %w",
			result.name,
			errServerStoppedUnexpectedly,
		)
	}

	return fmt.Errorf("%s serve: %w", result.name, result.err)
}

// collectServeErrors aguarda a quantidade indicada de resultados e preserva
// erros inesperados de encerramento.
func collectServeErrors(
	results <-chan serveResult,
	count int,
) []error {
	var serveErrors []error

	for range count {
		result := <-results
		if result.err != nil {
			serveErrors = append(
				serveErrors,
				fmt.Errorf("%s serve: %w", result.name, result.err),
			)
		}
	}

	return serveErrors
}

// wrapShutdownError adiciona contexto ao erro de encerramento.
func wrapShutdownError(err error) error {
	if err == nil {
		return nil
	}

	return fmt.Errorf("shutdown servers: %w", err)
}

// closeListeners fecha todos os listeners recebidos e preserva os erros.
func closeListeners(listeners ...net.Listener) error {
	var closeErrors []error

	for _, listener := range listeners {
		if listener == nil {
			continue
		}

		if err := listener.Close(); err != nil &&
			!errors.Is(err, net.ErrClosed) {
			closeErrors = append(
				closeErrors,
				fmt.Errorf("close listener %s: %w", listener.Addr(), err),
			)
		}
	}

	return errors.Join(closeErrors...)
}

// resourceEntriesToInt converte um limite de entradas para int,
// respeitando a capacidade da arquitetura em execução.
func resourceEntriesToInt(entries int64) (int, error) {
	maxInt := int64(^uint(0) >> 1)

	if entries <= 0 || entries > maxInt {
		return 0, fmt.Errorf(
			"idempotency maximum entries %d exceeds supported int range",
			entries,
		)
	}

	return int(entries), nil
}
