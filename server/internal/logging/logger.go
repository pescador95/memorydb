package logging

import (
	"fmt"
	"io"
	"log/slog"
	"strings"
)

// ParseLevel converte um nível textual para o nível correspondente do slog.
func ParseLevel(value string) (slog.Level, error) {
	switch strings.ToUpper(strings.TrimSpace(value)) {
	case "DEBUG":
		return slog.LevelDebug, nil
	case "INFO":
		return slog.LevelInfo, nil
	case "WARN":
		return slog.LevelWarn, nil
	case "ERROR":
		return slog.LevelError, nil
	default:
		return 0, fmt.Errorf(
			"invalid log level %q: expected DEBUG, INFO, WARN or ERROR",
			value,
		)
	}
}

// NewJSONLogger cria um logger estruturado no formato JSON.
func NewJSONLogger(output io.Writer, level slog.Level) *slog.Logger {
	return slog.New(slog.NewJSONHandler(output, &slog.HandlerOptions{
		Level:     level,
		AddSource: true,
	}))
}
