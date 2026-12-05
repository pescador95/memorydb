package logging

import (
	"bytes"
	"encoding/json"
	"log/slog"
	"testing"
)

func TestParseLevel(t *testing.T) {
	tests := []struct {
		name  string
		input string
		want  slog.Level
	}{
		{
			name:  "debug",
			input: "DEBUG",
			want:  slog.LevelDebug,
		},
		{
			name:  "info",
			input: "INFO",
			want:  slog.LevelInfo,
		},
		{
			name:  "warn",
			input: "WARN",
			want:  slog.LevelWarn,
		},
		{
			name:  "error",
			input: "ERROR",
			want:  slog.LevelError,
		},
		{
			name:  "case insensitive",
			input: "debug",
			want:  slog.LevelDebug,
		},
		{
			name:  "trim whitespace",
			input: " INFO ",
			want:  slog.LevelInfo,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := ParseLevel(tt.input)
			if err != nil {
				t.Fatalf("ParseLevel() error = %v", err)
			}

			if got != tt.want {
				t.Fatalf("ParseLevel() = %v, want %v", got, tt.want)
			}
		})
	}
}

func TestParseLevelRejectsInvalidValue(t *testing.T) {
	_, err := ParseLevel("TRACE")
	if err == nil {
		t.Fatal("ParseLevel() error = nil, want error")
	}
}

func TestNewJSONLogger(t *testing.T) {
	var output bytes.Buffer

	logger := NewJSONLogger(&output, slog.LevelInfo)

	logger.Info(
		"MemoryDB started",
		"address", ":6380",
		"connections", 1024,
	)

	var entry map[string]any

	if err := json.Unmarshal(output.Bytes(), &entry); err != nil {
		t.Fatalf("invalid JSON log: %v", err)
	}

	if got := entry["level"]; got != "INFO" {
		t.Errorf("log level = %v, want INFO", got)
	}

	if got := entry["msg"]; got != "MemoryDB started" {
		t.Errorf("log message = %v, want MemoryDB started", got)
	}

	if got := entry["address"]; got != ":6380" {
		t.Errorf("address = %v, want :6380", got)
	}

	if got := entry["connections"]; got != float64(1024) {
		t.Errorf("connections = %v, want 1024", got)
	}

	if _, exists := entry["time"]; !exists {
		t.Error("expected timestamp field")
	}
}

func TestNewJSONLoggerFiltersLowerLevels(t *testing.T) {
	var output bytes.Buffer

	logger := NewJSONLogger(&output, slog.LevelInfo)

	logger.Debug("debug message")
	logger.Info("info message")

	if output.Len() == 0 {
		t.Fatal("expected INFO message to be logged")
	}

	var entry map[string]any

	if err := json.Unmarshal(output.Bytes(), &entry); err != nil {
		t.Fatalf("invalid JSON log: %v", err)
	}

	if got := entry["msg"]; got != "info message" {
		t.Errorf("log message = %v, want info message", got)
	}
}
