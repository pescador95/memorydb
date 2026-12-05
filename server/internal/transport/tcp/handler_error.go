package tcp

import (
	"errors"
	"fmt"
)

// handlerErrorCategory representa a severidade operacional de uma falha
// ocorrida durante o processamento de uma conexão.
type handlerErrorCategory uint8

const (
	handlerErrorDebug handlerErrorCategory = iota + 1
	handlerErrorWarn
	handlerErrorError
)

// handlerError preserva a operação e a categoria da falha sem acoplar
// o Handler a uma implementação de logging.
type handlerError struct {
	category  handlerErrorCategory
	operation string
	err       error
}

func (e *handlerError) Error() string {
	return fmt.Sprintf("%s: %v", e.operation, e.err)
}

func (e *handlerError) Unwrap() error {
	return e.err
}

func newHandlerError(
	category handlerErrorCategory,
	operation string,
	err error,
) error {
	if err == nil {
		return nil
	}

	return &handlerError{
		category:  category,
		operation: operation,
		err:       err,
	}
}

func asHandlerError(err error) (*handlerError, bool) {
	var target *handlerError

	if !errors.As(err, &target) {
		return nil, false
	}

	return target, true
}
