package tcp

import (
	"errors"
	"testing"
)

func TestHandlerErrorPreservesClassificationAndCause(t *testing.T) {
	cause := errors.New("underlying failure")

	tests := []struct {
		name      string
		category  handlerErrorCategory
		operation string
	}{
		{
			name:      "debug",
			category:  handlerErrorDebug,
			operation: "read request frame",
		},
		{
			name:      "warn",
			category:  handlerErrorWarn,
			operation: "decode request",
		},
		{
			name:      "error",
			category:  handlerErrorError,
			operation: "encode response",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := newHandlerError(
				tt.category,
				tt.operation,
				cause,
			)

			handlerErr, ok := asHandlerError(err)
			if !ok {
				t.Fatal("expected handlerError")
			}

			if handlerErr.category != tt.category {
				t.Errorf(
					"category = %d, want %d",
					handlerErr.category,
					tt.category,
				)
			}

			if handlerErr.operation != tt.operation {
				t.Errorf(
					"operation = %q, want %q",
					handlerErr.operation,
					tt.operation,
				)
			}

			if !errors.Is(err, cause) {
				t.Errorf("error chain does not preserve original cause")
			}
		})
	}
}

func TestAsHandlerErrorRejectsUnclassifiedError(t *testing.T) {
	err := errors.New("unclassified failure")

	if _, ok := asHandlerError(err); ok {
		t.Fatal("expected unclassified error to be rejected")
	}
}

func TestNewHandlerErrorReturnsNilForNilCause(t *testing.T) {
	if err := newHandlerError(
		handlerErrorError,
		"encode response",
		nil,
	); err != nil {
		t.Fatalf("error = %v, want nil", err)
	}
}
