package main

import (
	"bufio"
	"context"
	"flag"
	"fmt"
	"os"
	"strings"
	"time"

	memorydb "github.com/pescador95/memorydb/drivers/go"
)

const (
	dialTimeout = 10 * time.Second
	pingTimeout = 10 * time.Second
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run() error {
	address := flag.String("address", "", "Endereço TCP do MemoryDB")
	flag.Parse()

	if strings.TrimSpace(*address) == "" {
		return fmt.Errorf("o endereço TCP do MemoryDB é obrigatório")
	}

	dialContext, cancelDial := context.WithTimeout(
		context.Background(),
		dialTimeout,
	)
	defer cancelDial()

	client, err := memorydb.DialContext(dialContext, *address)
	if err != nil {
		return fmt.Errorf("conectar ao MemoryDB: %w", err)
	}
	defer client.Close()

	fmt.Println("CONNECTED")

	scanner := bufio.NewScanner(os.Stdin)

	for scanner.Scan() {
		command := strings.TrimSpace(scanner.Text())

		switch command {
		case "PING":
			if err := ping(client); err != nil {
				return err
			}

			fmt.Println("PONG")

		case "CLOSE":
			if err := client.Close(); err != nil {
				return fmt.Errorf("fechar conexão com MemoryDB: %w", err)
			}

			fmt.Println("CLOSED")
			return nil

		default:
			return fmt.Errorf("comando desconhecido: %q", command)
		}
	}

	if err := scanner.Err(); err != nil {
		return fmt.Errorf("ler comando: %w", err)
	}

	return nil
}

func ping(client *memorydb.Client) error {
	ctx, cancel := context.WithTimeout(
		context.Background(),
		pingTimeout,
	)
	defer cancel()

	if err := client.PingContext(ctx); err != nil {
		return fmt.Errorf("executar PING no MemoryDB: %w", err)
	}

	return nil
}
