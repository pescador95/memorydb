package tcp

import "time"

// HandlerObserver recebe eventos relacionados ao processamento de requisições.
// A implementação não deve bloquear nem executar operações demoradas.
type HandlerObserver interface {
	RequestReceived(operation string)
	RequestDuration(operation string, duration time.Duration)
	RequestCompleted(operation, result string)
	ProtocolError()
	AddInFlightRequests(delta int)
	AddProcessingMemoryReserved(delta int64)
}

// ServerObserver recebe eventos relacionados às conexões TCP.
type ServerObserver interface {
	AddActiveConnections(delta int)
	RejectedConnection()
}
