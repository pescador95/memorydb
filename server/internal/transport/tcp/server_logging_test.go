package tcp

import (
	"bytes"
	"encoding/json"
	"errors"
	"log/slog"
	"testing"
)

func newServerLoggingTestLogger(output *bytes.Buffer) *slog.Logger {
	return slog.New(slog.NewJSONHandler(output, &slog.HandlerOptions{
		Level: slog.LevelDebug,
	}))
}

func parseServerLogRecord(t *testing.T, output *bytes.Buffer) map[string]any {
	t.Helper()

	var record map[string]any

	if err := json.Unmarshal(output.Bytes(), &record); err != nil {
		t.Fatalf("json.Unmarshal() error = %v", err)
	}

	return record
}

func TestServerLogConnectionErrorUsesExpectedLevels(t *testing.T) {
	tests := []struct {
		name      string
		category  handlerErrorCategory
		wantLevel string
	}{
		{
			name:      "debug",
			category:  handlerErrorDebug,
			wantLevel: "DEBUG",
		},
		{
			name:      "warning",
			category:  handlerErrorWarn,
			wantLevel: "WARN",
		},
		{
			name:      "error",
			category:  handlerErrorError,
			wantLevel: "ERROR",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			var output bytes.Buffer

			server := &Server{
				logger: newServerLoggingTestLogger(&output),
			}

			cause := errors.New("connection processing failure")
			err := newHandlerError(
				tt.category,
				"read request frame",
				cause,
			)

			server.logConnectionError(err)

			if output.Len() == 0 {
				t.Fatal("expected a log record")
			}

			record := parseServerLogRecord(t, &output)

			if got := record["level"]; got != tt.wantLevel {
				t.Errorf("log level = %v, want %s", got, tt.wantLevel)
			}

			if got := record["msg"]; got != "TCP connection processing failed" {
				t.Errorf("log message = %v, want TCP connection processing failed", got)
			}

			if got := record["operation"]; got != "read request frame" {
				t.Errorf("operation = %v, want read request frame", got)
			}

			if got := record["error"]; got != cause.Error() {
				t.Errorf("error = %v, want %q", got, cause.Error())
			}
		})
	}
}

func TestServerLogConnectionErrorIgnoresNilLogger(t *testing.T) {
	server := &Server{}

	err := newHandlerError(
		handlerErrorError,
		"encode response",
		errors.New("encoding failure"),
	)

	// Não deve provocar panic quando não há logger configurado.
	server.logConnectionError(err)
}

func TestServerLogConnectionErrorIgnoresNilError(t *testing.T) {
	var output bytes.Buffer

	server := &Server{
		logger: newServerLoggingTestLogger(&output),
	}

	server.logConnectionError(nil)

	if output.Len() != 0 {
		t.Fatalf("unexpected log output: %s", output.String())
	}
}

func TestServerLogConnectionErrorIgnoresUnclassifiedError(t *testing.T) {
	var output bytes.Buffer

	server := &Server{
		logger: newServerLoggingTestLogger(&output),
	}

	server.logConnectionError(errors.New("unclassified failure"))

	if output.Len() != 0 {
		t.Fatalf("unexpected log output: %s", output.String())
	}
}

func TestServerLogConnectionErrorSuppressesDebugDuringShutdown(t *testing.T) {
	var output bytes.Buffer

	server := &Server{
		logger:       newServerLoggingTestLogger(&output),
		shuttingDown: true,
	}

	err := newHandlerError(
		handlerErrorDebug,
		"read request frame",
		errors.New("connection closed"),
	)

	server.logConnectionError(err)

	if output.Len() != 0 {
		t.Fatalf("unexpected log during shutdown: %s", output.String())
	}
}

func TestServerLogConnectionErrorKeepsWarningsAndErrorsDuringShutdown(t *testing.T) {
	tests := []struct {
		name      string
		category  handlerErrorCategory
		wantLevel string
	}{
		{
			name:      "warning",
			category:  handlerErrorWarn,
			wantLevel: "WARN",
		},
		{
			name:      "error",
			category:  handlerErrorError,
			wantLevel: "ERROR",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			var output bytes.Buffer

			server := &Server{
				logger:       newServerLoggingTestLogger(&output),
				shuttingDown: true,
			}

			err := newHandlerError(
				tt.category,
				"decode request",
				errors.New("request processing failure"),
			)

			server.logConnectionError(err)

			if output.Len() == 0 {
				t.Fatal("expected a log record during shutdown")
			}

			record := parseServerLogRecord(t, &output)

			if got := record["level"]; got != tt.wantLevel {
				t.Errorf("log level = %v, want %s", got, tt.wantLevel)
			}
		})
	}
}
