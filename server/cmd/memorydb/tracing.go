package main

import (
	"context"
	"fmt"
	"net/url"

	serverconfig "github.com/pescador95/memorydb/server/internal/config"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracehttp"
	"go.opentelemetry.io/otel/exporters/stdout/stdouttrace"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
)

func newTraceProvider(config serverconfig.Config) (*sdktrace.TracerProvider, error) {
	if !config.TraceStdout && config.TraceOTLPEndpoint == "" {
		return nil, nil
	}

	options := []sdktrace.TracerProviderOption{
		sdktrace.WithResource(resource.NewSchemaless(attribute.String("service.name", "memorydb"))),
	}

	if config.TraceOTLPEndpoint != "" {
		endpoint, err := url.Parse(config.TraceOTLPEndpoint)
		if err != nil || endpoint.Hostname() == "" ||
			(endpoint.Scheme != "http" && endpoint.Scheme != "https") ||
			endpoint.User != nil || endpoint.RawQuery != "" || endpoint.Fragment != "" {
			return nil, fmt.Errorf("MEMORYDB_TRACE_OTLP_ENDPOINT must be an HTTP(S) URL without credentials, query or fragment")
		}
		if endpoint.Path == "" || endpoint.Path == "/" {
			endpoint.Path = "/v1/traces"
		}
		exporter, err := otlptracehttp.New(context.Background(), otlptracehttp.WithEndpointURL(endpoint.String()))
		if err != nil {
			return nil, fmt.Errorf("create OTLP trace exporter: %w", err)
		}
		options = append(options, sdktrace.WithBatcher(exporter))
	}

	if config.TraceStdout {
		exporter, err := stdouttrace.New()
		if err != nil {
			return nil, fmt.Errorf("create stdout trace exporter: %w", err)
		}
		options = append(options, sdktrace.WithBatcher(exporter))
	}

	return sdktrace.NewTracerProvider(options...), nil
}
