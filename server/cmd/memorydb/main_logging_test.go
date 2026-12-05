package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"strings"
	"testing"

	serverconfig "github.com/pescador95/memorydb/server/internal/config"
)

const unexpectedShutdownLogMessage = "Shutdown attempt finished after unexpected server termination"

func TestRunWithOutputLogsConfigurationFailureAsJSON(t *testing.T) {
	sentinel := errors.New("configuration failure")

	var output bytes.Buffer

	err := runWithOutput(
		func() (serverconfig.Config, error) {
			return serverconfig.Config{}, sentinel
		},
		func(network, address string) (net.Listener, error) {
			t.Fatal("listen must not be called after configuration failure")
			return nil, nil
		},
		func(
			parent context.Context,
			signals ...os.Signal,
		) (context.Context, context.CancelFunc) {
			t.Fatal("notifyContext must not be called after configuration failure")
			return nil, nil
		},
		&output,
	)

	if !errors.Is(err, sentinel) {
		t.Fatalf("expected error %v, got %v", sentinel, err)
	}

	records := parseLogRecords(t, output.String())
	if len(records) != 1 {
		t.Fatalf("got %d log records, want 1", len(records))
	}

	record := records[0]

	if record["level"] != "ERROR" {
		t.Errorf("level = %v, want ERROR", record["level"])
	}

	if record["msg"] != "MemoryDB startup or runtime failed" {
		t.Errorf("msg = %v, want startup/runtime failure message", record["msg"])
	}

	errorField, ok := record["error"].(string)
	if !ok || !strings.Contains(errorField, sentinel.Error()) {
		t.Errorf("error field = %v, want %q", record["error"], sentinel.Error())
	}

	source, ok := record["source"].(map[string]any)
	if !ok {
		t.Fatalf("source = %v, want object", record["source"])
	}

	if source["file"] == nil || source["line"] == nil || source["function"] == nil {
		t.Errorf("source is missing file, line or function: %v", source)
	}
}

func TestRunWithOutputLogsUnexpectedServeWithSuccessfulShutdown(t *testing.T) {
	serveErr := errors.New("unexpected accept failure")

	listener := &failingListener{
		err: serveErr,
	}

	config := validServerConfig(":6380")

	var output bytes.Buffer

	err := runWithOutput(
		func() (serverconfig.Config, error) {
			return config, nil
		},
		listenWithTCPListener(t, config, listener),
		func(
			parent context.Context,
			signals ...os.Signal,
		) (context.Context, context.CancelFunc) {
			return context.WithCancel(parent)
		},
		&output,
	)

	if !errors.Is(err, serveErr) {
		t.Fatalf("expected serve error %v, got %v", serveErr, err)
	}

	t.Logf("captured logs:\n%s", output.String())

	record := findLogRecord(t, output.String(), unexpectedShutdownLogMessage)

	if record["component"] != "TCP" {
		t.Errorf("component = %v, want TCP", record["component"])
	}

	if shutdownError, exists := record["shutdown_error"]; !exists {
		t.Fatal("shutdown_error field is missing")
	} else if shutdownError != nil {
		t.Errorf("shutdown_error = %v, want null", shutdownError)
	}
}

func TestRunWithOutputLogsUnexpectedServeWithShutdownFailure(t *testing.T) {
	serveErr := errors.New("unexpected accept failure")
	shutdownErr := errors.New("listener close failure")

	listener := &failingAcceptAndCloseListener{
		acceptErr: serveErr,
		closeErr:  shutdownErr,
	}

	config := validServerConfig(":6380")

	var output bytes.Buffer

	err := runWithOutput(
		func() (serverconfig.Config, error) {
			return config, nil
		},
		listenWithTCPListener(t, config, listener),
		func(
			parent context.Context,
			signals ...os.Signal,
		) (context.Context, context.CancelFunc) {
			return context.WithCancel(parent)
		},
		&output,
	)

	if !errors.Is(err, serveErr) {
		t.Errorf("expected serve error %v, got %v", serveErr, err)
	}

	if !errors.Is(err, shutdownErr) {
		t.Errorf("expected shutdown error %v, got %v", shutdownErr, err)
	}

	t.Logf("captured logs:\n%s", output.String())

	record := findLogRecord(t, output.String(), unexpectedShutdownLogMessage)

	if record["component"] != "TCP" {
		t.Errorf("component = %v, want TCP", record["component"])
	}

	shutdownError, ok := record["shutdown_error"].(string)
	if !ok {
		t.Fatalf("shutdown_error = %v (%T), want string", record["shutdown_error"], record["shutdown_error"])
	}

	if !strings.Contains(shutdownError, shutdownErr.Error()) {
		t.Errorf("shutdown_error = %q, want it to contain %q", shutdownError, shutdownErr)
	}
}

func findLogRecord(
	t *testing.T,
	output string,
	message string,
) map[string]any {
	t.Helper()

	for _, record := range parseLogRecords(t, output) {
		if record["msg"] == message {
			return record
		}
	}

	t.Fatalf("log record %q not found in output:\n%s", message, output)
	return nil
}

func parseLogRecords(t *testing.T, output string) []map[string]any {
	t.Helper()

	var records []map[string]any

	for _, line := range strings.Split(strings.TrimSpace(output), "\n") {
		if line == "" {
			continue
		}

		var record map[string]any

		if err := json.Unmarshal([]byte(line), &record); err != nil {
			t.Fatalf("invalid JSON log record: %v\nrecord: %s", err, line)
		}

		records = append(records, record)
	}

	return records
}
