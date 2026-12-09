package main

import (
	"bytes"
	"context"
	"fmt"
	"time"

	memorydb "github.com/pescador95/memorydb/drivers/go"
)

func run() error {
	ctx, cancel := context.WithTimeout(
		context.Background(),
		10*time.Second,
	)
	defer cancel()

	client, err := memorydb.DialContext(ctx, "127.0.0.1:6380")
	if err != nil {
		return fmt.Errorf("conectar: %w", err)
	}
	defer client.Close()

	key := fmt.Sprintf("metrics-smoke:%d", time.Now().UnixNano())
	expected := []byte("prometheus-validation")

	setID, err := memorydb.NewOperationID()
	if err != nil {
		return fmt.Errorf("gerar OperationID SET: %w", err)
	}

	if err := client.SetContext(ctx, setID, key, expected); err != nil {
		return fmt.Errorf("SET: %w", err)
	}
	fmt.Println("SET: OK")

	value, found, err := client.GetContext(ctx, key)
	if err != nil {
		return fmt.Errorf("GET: %w", err)
	}
	if !found {
		return fmt.Errorf("GET: chave não encontrada")
	}
	if !bytes.Equal(value, expected) {
		return fmt.Errorf("GET: valor diferente do esperado")
	}
	fmt.Println("GET: OK")

	deleteID, err := memorydb.NewOperationID()
	if err != nil {
		return fmt.Errorf("gerar OperationID DELETE: %w", err)
	}

	deleted, err := client.DeleteContext(ctx, deleteID, key)
	if err != nil {
		return fmt.Errorf("DELETE: %w", err)
	}
	if !deleted {
		return fmt.Errorf("DELETE: chave não foi removida")
	}
	fmt.Println("DELETE: OK")

	_, found, err = client.GetContext(ctx, key)
	if err != nil {
		return fmt.Errorf("GET após DELETE: %w", err)
	}
	if found {
		return fmt.Errorf("GET após DELETE: chave ainda existe")
	}
	fmt.Println("GET após DELETE: OK")

	return nil
}

func main() {
	if err := run(); err != nil {
		fmt.Println("ERRO:", err)
		panic(err)
	}
}
