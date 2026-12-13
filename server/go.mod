module github.com/pescador95/memorydb/server

go 1.27.0

require (
	github.com/pescador95/memorydb/drivers/go v0.1.0
	github.com/pescador95/memorydb/protocol/generated/go v0.1.0
	github.com/pescador95/memorydb/storage/go v0.1.0
	github.com/pescador95/memorydb/transport/tcp/go v0.1.0
	github.com/prometheus/client_golang v1.25.0
	go.opentelemetry.io/otel v1.38.0
	go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracehttp v1.38.0
	go.opentelemetry.io/otel/exporters/stdout/stdouttrace v1.38.0
	go.opentelemetry.io/otel/sdk v1.38.0
	go.opentelemetry.io/otel/trace v1.38.0
	go.opentelemetry.io/proto/otlp v1.7.1
	google.golang.org/protobuf v1.36.12
)
