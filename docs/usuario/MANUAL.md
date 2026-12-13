# Manual do MemoryDB

## 1. Visão geral

MemoryDB é um servidor chave-valor em memória, implementado em Go, que permite armazenar, consultar, substituir e remover valores por meio de comandos enviados por TCP.

A comunicação utiliza mensagens Protocol Buffers (Protobuf), encapsuladas em frames com prefixo de tamanho.

A implementação atual oferece:

- Comandos PING, SET, GET e DELETE.
- Chaves do tipo `string` e valores do tipo `[]byte`.
- Armazenamento compartilhado entre conexões da mesma instância.
- Atendimento concorrente de múltiplas conexões.
- Limite configurável de conexões TCP simultâneas.
- Timeouts configuráveis de leitura e escrita.
- Encerramento gracioso e forçado do servidor.
- Driver cliente para aplicações Go.
- Operações do driver com suporte a `context.Context`.
- Configuração operacional por variáveis de ambiente nos executáveis do servidor e do cliente de demonstração.
- Configuração explícita de conexão pela API pública do driver Go.
- Idempotência server-side para SET e DELETE, por meio de `OperationID`.
- Deduplicação de operações e reprodução de respostas enquanto os registros estão retidos.
- Tratamento de erros de aplicação, falhas de comunicação e resultados indeterminados.
- Logs operacionais estruturados em JSON, enviados para stdout, com nível configurável.
- Métricas operacionais no formato Prometheus, disponibilizadas por um servidor HTTP independente.

O armazenamento e os registros de idempotência são exclusivamente em memória. Os dados e o histórico de operações são perdidos quando o processo do servidor termina ou é reiniciado.

## 2. Pré-requisitos

Para executar o projeto localmente:

- Go 1.27.4.
- Repositório MemoryDB clonado.
- Workspace Go disponível no arquivo `go.work` da raiz.
- Porta TCP disponível para o servidor, por padrão `6380`.
- Utilitários de linha de comando utilizados pelos scripts, como `find`, `xargs`, `awk`, `sort`, `tail`, `mktemp` e `rm`.
- Bash disponível para executar os scripts de validação.

O projeto é organizado em módulos Go independentes. A raiz do repositório contém um workspace Go, mas não é, por si só, um módulo Go. Por isso, os comandos de execução e validação devem ser realizados no módulo correspondente.

### 2.1. Organização dos módulos

O workspace atual contém sete módulos Go independentes:

| Módulo | Diretório | Responsabilidade |
|---|---|---|
| API | `api` | Contratos e tipos públicos compartilhados |
| Driver Go | `drivers/go` | Biblioteca cliente para comunicação com o servidor |
| Protobuf gerado | `protocol/generated/go` | Tipos Go gerados a partir do contrato Protobuf |
| Servidor | `server` | Executável, Engine, protocolo interno, codec, handler, idempotência e configuração do servidor |
| Shared | `shared` | Configurações e definições compartilhadas |
| Storage | `storage/go` | Implementação independente do armazenamento em memória |
| Transporte TCP | `transport/tcp/go` | Framing e abstrações de conexão TCP reutilizáveis |

O módulo Storage possui seu próprio `go.mod` e pode ser desenvolvido e testado independentemente como biblioteca Go.

A implementação do Storage, entretanto, não é um serviço ou processo separado. O executável do servidor instancia a implementação concreta e a fornece ao Engine por meio de uma interface definida em `server/internal/engine/storage.go`.

Engine e Storage são executados no mesmo processo, no mesmo espaço de endereçamento e heap, por chamadas locais Go. Não existe comunicação RPC, IPC ou tráfego de rede entre esses componentes.

## 3. Executar o servidor

### 3.1. Iniciar

Na raiz do repositório, entre no módulo `server`:

```bash
cd server
go run ./cmd/memorydb
```

Por padrão, o servidor escuta em `:6380`, ou seja, na porta 6380 em todas as interfaces de rede disponíveis.

O endereço pode ser alterado pela variável de ambiente `MEMORYDB_ADDR`.

PowerShell:

```powershell
$env:MEMORYDB_ADDR = "127.0.0.1:6380"
go run ./cmd/memorydb
```

Linux:

```bash
MEMORYDB_ADDR=127.0.0.1:6380 go run ./cmd/memorydb
```

O servidor carrega a configuração de recursos durante o startup. O perfil padrão é `mid`; ele define os limites iniciais de Storage, idempotência, conexões, requisições em processamento e tamanho de frame.

#### Configurações operacionais do servidor

| Variável | Padrão | Descrição |
|---|---:|---|
| `MEMORYDB_ADDR` | `:6380` | Endereço TCP no qual o servidor escuta |
| `MEMORYDB_HEALTH_ADDR` | `:8081` | Endereço do servidor HTTP de health |
| `MEMORYDB_METRICS_ADDR` | `127.0.0.1:9090` | Endereço do servidor HTTP de métricas Prometheus |
| `MEMORYDB_SHUTDOWN_TIMEOUT` | `10s` | Prazo para encerramento do servidor |
| `MEMORYDB_READ_TIMEOUT` | `30s` | Timeout de cada operação de leitura TCP |
| `MEMORYDB_WRITE_TIMEOUT` | `10s` | Timeout de cada operação de escrita TCP |
| `MEMORYDB_LOG_LEVEL` | `INFO` | Severidade mínima dos logs: `DEBUG`, `INFO`, `WARN` ou `ERROR` |
| `MEMORYDB_TRACE_STDOUT` | `false` | Use `true` para exportar spans OpenTelemetry em JSON no stdout, sem Collector. |
| `MEMORYDB_TRACE_OTLP_ENDPOINT` | vazio (desativado) | URL OTLP/HTTP, por exemplo `http://localhost:4318/v1/traces`. Use HTTPS para receptores remotos. Sem caminho, usa `/v1/traces`. Pode ser usado com o stdout. |

Os timeouts de leitura e escrita são aplicados individualmente às operações de I/O. Eles não representam um prazo global para toda a conexão ou execução do comando. O limite de requisições em processamento é compartilhado pelo Handler entre as conexões do servidor, não sendo um limite independente por conexão.

O endereço HTTP de health disponibiliza os endpoints `/livez` e `/readyz`. O endereço de métricas disponibiliza o endpoint `/metrics`.

Configurar `MEMORYDB_METRICS_ADDR` com valor vazio desabilita o servidor HTTP de métricas.

#### Logging operacional

O servidor escreve logs estruturados em JSON no stdout. O nível padrão é `INFO`; configure `MEMORYDB_LOG_LEVEL` com `DEBUG`, `INFO`, `WARN` ou `ERROR`. A variável aceita letras maiúsculas ou minúsculas e espaços externos. Um valor inválido impede a inicialização.

Exemplo Linux:

```bash
MEMORYDB_LOG_LEVEL=DEBUG go run ./cmd/memorydb
```

Exemplo PowerShell:

```powershell
$env:MEMORYDB_LOG_LEVEL = "DEBUG"
go run ./cmd/memorydb
```

Os eventos incluem configuração de recursos, inicialização dos listeners, solicitação e conclusão do shutdown, falhas de inicialização/execução e erros classificados no processamento das conexões TCP. O nível `DEBUG` pode gerar mais eventos de falhas de I/O e limites de admissão. Durante o shutdown, erros de I/O classificados como `DEBUG` são suprimidos para evitar ruído; eventos `WARN` e `ERROR` permanecem registrados.

Os logs não incluem valores de chaves, valores armazenados ou payloads das requisições. O MemoryDB não registra individualmente cada comando.

Os logs continuam locais em stdout: coleta, rotação, retenção e envio de logs devem ser providenciados pelo ambiente de execução.

#### Métricas Prometheus

O MemoryDB disponibiliza métricas operacionais no formato Prometheus por meio de um servidor HTTP independente do transporte TCP e do servidor HTTP de health.

A configuração é realizada pela variável:

| Variável | Padrão | Descrição |
|---|---|---|
| `MEMORYDB_METRICS_ADDR` | `127.0.0.1:9090` | Endereço no qual o servidor HTTP de métricas escuta |

O endpoint de exposição é:

```text
/metrics
```

Exemplo de consulta local:

```bash
curl http://127.0.0.1:9090/metrics
```

O servidor utiliza um registry Prometheus próprio por instância. A coleta inicial dos indicadores de Storage e idempotência ocorre durante a inicialização do coletor, com atualização periódica a cada cinco segundos.

As métricas disponíveis são:

| Métrica | Finalidade |
|---|---|
| `memorydb_requests_received_total` | Total de requisições recebidas |
| `memorydb_requests_completed_total` | Total de requisições concluídas |
| `memorydb_request_duration_seconds` | Duração das requisições |
| `memorydb_active_connections` | Quantidade de conexões TCP ativas |
| `memorydb_rejected_connections_total` | Total de conexões rejeitadas |
| `memorydb_in_flight_requests` | Quantidade de requisições em processamento |
| `memorydb_processing_memory_reserved_bytes` | Memória lógica reservada para processamento |
| `memorydb_protocol_errors_total` | Total de erros de protocolo |
| `memorydb_storage_entries` | Quantidade de entradas no Storage |
| `memorydb_storage_memory_used_bytes` | Memória lógica contabilizada pelo Storage |
| `memorydb_idempotency_entries` | Quantidade de registros de idempotência |
| `memorydb_idempotency_memory_used_bytes` | Memória lógica contabilizada pela idempotência |

Os indicadores de requisições e conexões são atualizados pelos componentes de processamento e transporte. Os indicadores de Storage e idempotência são coletados periodicamente a partir dos respectivos componentes.

As métricas utilizam labels de baixa cardinalidade, limitados a informações operacionais como operação (`PING`, `GET`, `SET`, `DELETE` ou `UNKNOWN`) e resultado (`success` ou `error`), conforme aplicável.

Não são utilizados como labels valores de chaves, valores armazenados, `RequestID`, `OperationID` ou identificadores de clientes. Isso evita a criação de séries temporais com cardinalidade elevada ou informações de negócio.

As métricas de memória `memorydb_*` representam contabilização lógica dos componentes. Para o processo, consulte `process_resident_memory_bytes` (RSS ou working set no Windows) e `process_cpu_seconds_total` (segundos acumulados de CPU). Portanto, não devem ser interpretadas como indicadores de memória física ou virtual efetivamente utilizada.

O endpoint não possui autenticação ou TLS nativos. Por padrão, escuta em `127.0.0.1:9090`, limitando o acesso ao loopback do ambiente em que o servidor está executando. Para disponibilizá-lo externamente, o operador deve configurar explicitamente o endereço e proteger a exposição na infraestrutura.

Valor vazio em `MEMORYDB_METRICS_ADDR` desabilita o servidor HTTP de métricas.

Exemplo Linux:

```bash
MEMORYDB_METRICS_ADDR=127.0.0.1:9090 \
go run ./cmd/memorydb
```

Exemplo PowerShell:

```powershell
$env:MEMORYDB_METRICS_ADDR = "127.0.0.1:9090"
go run ./cmd/memorydb
```

As métricas não substituem logs. As métricas apresentam séries temporais agregadas; os logs registram eventos operacionais estruturados. O MemoryDB ainda não oferece dashboards, regras de alerta ou integração automática com uma instalação externa do Prometheus.

#### Perfil e limites de recursos

| Variável | Padrão no perfil `mid` | Descrição |
|---|---:|---|
| `MEMORYDB_RESOURCE_PROFILE` | `mid` | Perfil `low`, `mid`, `high`, `auto` ou `custom` |
| `MEMORYDB_RESOURCE_CPU` | Não definida; obrigatória em `custom` | Capacidade de CPU informada pelo operador |
| `MEMORYDB_RESOURCE_MEMORY` | Não definida; obrigatória em `custom` | Orçamento de memória informado pelo operador |
| `MEMORYDB_STORAGE_MAX_ENTRIES` | `500000` | Override do máximo de entradas do Storage |
| `MEMORYDB_STORAGE_MEMORY_BUDGET` | 55% do orçamento do processo | Override do orçamento lógico do Storage |
| `MEMORYDB_STORAGE_MAX_KEY_SIZE` | `512` bytes | Tamanho máximo da chave |
| `MEMORYDB_STORAGE_MAX_VALUE_SIZE` | `64KiB` | Tamanho máximo do valor |
| `MEMORYDB_IDEMPOTENCY_MAX_ENTRIES` | `100000` | Máximo de registros de idempotência |
| `MEMORYDB_IDEMPOTENCY_CAPACITY` | Alias legado | Alias de `MEMORYDB_IDEMPOTENCY_MAX_ENTRIES` |
| `MEMORYDB_IDEMPOTENCY_MEMORY_BUDGET` | 15% do orçamento do processo | Orçamento lógico da idempotência |
| `MEMORYDB_IDEMPOTENCY_RETENTION` | `24h` | Retenção dos registros concluídos |
| `MEMORYDB_MAX_CONNECTIONS` | `1024` | Máximo de conexões TCP simultâneas |
| `MEMORYDB_MAX_IN_FLIGHT_REQUESTS` | `256` | Máximo de requisições em processamento |
| `MEMORYDB_MAX_FRAME_PAYLOAD_SIZE` | `256KiB` | Tamanho máximo do payload de cada frame |
| `MEMORYDB_PROCESSING_MEMORY_BUDGET` | 15% do orçamento do processo | Orçamento lógico de processamento |
| `MEMORYDB_RUNTIME_MEMORY_BUDGET` | 15% do orçamento do processo | Parcela reservada ao runtime |

Os valores da tabela são os do perfil `mid`. Os perfis `low` e `high` possuem limites diferentes. `auto` calcula o dimensionamento com base na capacidade detectada; `custom` utiliza CPU e orçamento de memória informados explicitamente. Presets fixos podem ser rejeitados quando excederem os recursos disponíveis.

No perfil `mid`, o orçamento total de memória do processo é 1 GiB, dividido em 55% para Storage, 15% para Idempotência, 15% para Processamento e 15% para Runtime. Esses orçamentos são contabilizações lógicas por componente, não um limite rígido de heap ou RSS. A parcela Runtime ainda não é aplicada por `GOMEMLIMIT`.

Exemplo Linux utilizando o perfil automático:

```bash
MEMORYDB_RESOURCE_PROFILE=auto \
MEMORYDB_ADDR=127.0.0.1:6380 \
go run ./cmd/memorydb
```

Exemplo Linux utilizando o perfil customizado:

```bash
MEMORYDB_RESOURCE_PROFILE=custom \
MEMORYDB_RESOURCE_CPU=1500m \
MEMORYDB_RESOURCE_MEMORY=2GiB \
MEMORYDB_MAX_CONNECTIONS=1500 \
MEMORYDB_IDEMPOTENCY_MAX_ENTRIES=150000 \
MEMORYDB_IDEMPOTENCY_RETENTION=48h \
go run ./cmd/memorydb
```

Exemplo PowerShell:

```powershell
$env:MEMORYDB_RESOURCE_PROFILE = "custom"
$env:MEMORYDB_RESOURCE_CPU = "1500m"
$env:MEMORYDB_RESOURCE_MEMORY = "2GiB"
$env:MEMORYDB_MAX_CONNECTIONS = "1500"
$env:MEMORYDB_IDEMPOTENCY_MAX_ENTRIES = "150000"
$env:MEMORYDB_IDEMPOTENCY_RETENTION = "48h"

go run ./cmd/memorydb
```

A capacidade de CPU aceita cores ou millicores, por exemplo `1.5` ou `1500m`. Tamanhos de memória aceitam bytes e unidades decimais/binárias, como `512MB`, `2GB`, `512MiB` e `2GiB`.

Se `MEMORYDB_IDEMPOTENCY_MAX_ENTRIES` e `MEMORYDB_IDEMPOTENCY_CAPACITY` forem informadas ao mesmo tempo, os valores precisam ser iguais; valores divergentes impedem o startup.

Os overrides são validados em conjunto. Uma configuração inválida — por exemplo, orçamentos que não somam o orçamento total do processo, valores não positivos ou valor máximo maior que o payload máximo do frame — impede a inicialização.

A detecção de recursos varia por sistema operacional:

- Linux: CPU e memória do host, com limites aplicáveis de cgroups v1/v2;
- Windows: CPU e memória disponíveis no host; limites de Windows Job Objects ainda não são consultados;
- outras plataformas: detecção não implementada.

Consulte o [guia de dimensionamento de recursos](../tecnica/RECURSOS.md) para os valores completos dos perfis, algoritmo, variáveis de ambiente e limitações.

Para remover uma variável na sessão atual do PowerShell:

```powershell
Remove-Item Env:MEMORYDB_ADDR
```

As configurações e seus valores padrão são implementados em `server/internal/config` e `shared/config`.

**Segurança:** o servidor não possui autenticação, autorização ou TLS. Escutar em todas as interfaces pode permitir que outros equipamentos alcancem o serviço, dependendo da configuração da rede e do firewall. O endpoint de métricas também não possui autenticação ou TLS nativos. Não exponha o MemoryDB nem suas métricas a redes não confiáveis.

### 3.2. Confirmar a inicialização

Quando o servidor inicia corretamente, registra um evento operacional estruturado em JSON indicando que os servidores foram iniciados.

O evento contempla a inicialização dos listeners configurados, incluindo TCP, health HTTP e, quando habilitado, métricas HTTP.

Os logs são enviados para stdout. A mensagem de inicialização deve ser interpretada juntamente com o nível e os demais campos estruturados do evento.

Se a porta estiver ocupada, o endereço for inválido ou alguma configuração não puder ser validada, o processo retorna um erro de inicialização.

### 3.3. Encerrar

No terminal em que o servidor está em execução, pressione `Ctrl+C`.

O executável trata SIGINT e SIGTERM e solicita o encerramento do servidor com o timeout configurado em `MEMORYDB_SHUTDOWN_TIMEOUT`. O padrão é 10 segundos.

O processo de shutdown possui as seguintes etapas:

1. O servidor interrompe a aceitação de novas conexões e fecha o listener TCP.
2. Aguarda a conclusão das conexões ativas enquanto o contexto de shutdown permite.
3. Se o contexto expirar antes da conclusão, fecha as conexões ainda ativas e retorna o erro do contexto, associado a eventual erro no fechamento do listener.
4. O executável encerra os componentes de coleta e os servidores HTTP de health e métricas conforme a sequência de shutdown implementada.

O fechamento forçado interrompe operações de I/O TCP bloqueadas. Não representa cancelamento genérico de qualquer operação que um handler possa executar fora dessas operações de rede.

Quando o contexto expira, o servidor não aguarda indefinidamente a conclusão das goroutines dos handlers. O estado permanece `STOPPING` até que o loop de aceitação e as conexões ativas terminem.

O executável trata um erro de shutdown como falha de encerramento e retorna pelo caminho de erro da aplicação.

Os dados em memória e os registros de idempotência são perdidos quando o processo termina.

## 4. Executar o cliente de demonstração

Com o servidor ativo, abra outro terminal na raiz do repositório:

```bash
cd api
go run ./client
```

O cliente demonstra:

1. Conexão com o servidor.
2. PING.
3. SET de uma chave.
4. GET do valor armazenado.
5. DELETE da chave.
6. GET após a exclusão para confirmar que ela não existe.

O cliente gera `OperationID` para as operações SET e DELETE.

O cliente de demonstração utiliza as seguintes variáveis de ambiente:

| Variável | Padrão | Descrição |
|---|---|---|
| `MEMORYDB_CLIENT_ADDR` | `127.0.0.1:6380` | Endereço TCP do servidor MemoryDB |
| `MEMORYDB_DIAL_TIMEOUT` | `5s` | Tempo máximo para estabelecer a conexão |

Exemplo PowerShell:

```powershell
$env:MEMORYDB_CLIENT_ADDR = "127.0.0.1:6381"
$env:MEMORYDB_DIAL_TIMEOUT = "10s"

go run ./client
```

Exemplo Linux:

```bash
MEMORYDB_CLIENT_ADDR=127.0.0.1:6381 \
MEMORYDB_DIAL_TIMEOUT=10s \
go run ./client
```

As variáveis ausentes ou vazias utilizam seus respectivos valores padrão. Um timeout explicitamente informado, mas inválido ou não positivo, impede a execução do cliente.

**Importante:** `MEMORYDB_ADDR` configura o endereço no qual o servidor escuta, enquanto `MEMORYDB_CLIENT_ADDR` configura o endereço ao qual o cliente de demonstração se conecta. Alterar a configuração do servidor não altera automaticamente a configuração do cliente.

Se o servidor utilizar um endereço diferente do padrão, configure o endereço correspondente no cliente de demonstração.

## 5. Utilizar o driver Go em outra aplicação

O módulo `drivers/go` disponibiliza uma biblioteca cliente para aplicações Go. Ele abstrai a conexão TCP, o framing e a serialização Protobuf.

O driver não mantém o armazenamento localmente: as operações são encaminhadas ao servidor MemoryDB.

O driver não realiza leitura automática de variáveis de ambiente. A aplicação consumidora deve fornecer explicitamente o endereço e, quando necessário, o timeout de conexão.

### 5.1. Instalação

O caminho de importação é:

```go
github.com/pescador95/memorydb/drivers/go
```

Crie uma aplicação Go:

```bash
mkdir minha-api
cd minha-api
go mod init minha-api
```

Após a publicação e disponibilização das versões do driver e de suas dependências, instale o módulo:

```bash
go get github.com/pescador95/memorydb/drivers/go@v0.1.0
go mod tidy
```

Substitua `v0.1.0` pela versão efetivamente publicada que deseja utilizar.

O driver depende também dos módulos de transporte TCP e protocolo Protobuf. Para que a instalação independente funcione, esses módulos precisam estar disponíveis nas versões declaradas nas dependências.

Durante o desenvolvimento dentro do repositório MemoryDB, o arquivo `go.work` resolve os módulos locais. Ele não é necessário na aplicação consumidora.

**Nota sobre distribuição:** a instalação acima pressupõe que as versões indicadas já estejam publicadas e acessíveis no mecanismo de resolução de módulos Go. A existência de uma versão declarada em um `go.mod`, isoladamente, não comprova que ela esteja publicada.

### 5.2. Importar

```go
import (
    memorydb "github.com/pescador95/memorydb/drivers/go"
)
```

O alias `memorydb` facilita a identificação dos tipos e funções da biblioteca.

### 5.3. Métodos disponíveis

| Operação | Método convencional | Método com contexto ou configuração |
|---|---|---|
| Conectar | `Dial(address)` | `DialContext(ctx, address)` |
| Conectar com configuração | `DialWithConfig(config)` | `DialContextWithConfig(ctx, config)` |
| Criar client a partir de conexão | `New(conn)` | — |
| Verificar comunicação | `Ping()` | `PingContext(ctx)` |
| Armazenar | `Set(operationID, key, value)` | `SetContext(ctx, operationID, key, value)` |
| Consultar | `Get(key)` | `GetContext(ctx, key)` |
| Excluir | `Delete(operationID, key)` | `DeleteContext(ctx, operationID, key)` |
| Encerrar | `Close()` | — |

Os métodos sem contexto utilizam `context.Background()` internamente.

`New(conn)` recebe uma conexão `net.Conn` existente e transfere sua propriedade ao client. Quando `Close()` for chamado, a conexão será encerrada.

Para configurar o estabelecimento da conexão, o driver disponibiliza o tipo `DialConfig`:

```go
import "time"

type DialConfig struct {
    Address string
    Timeout time.Duration
}
```

O campo `Address` informa o endereço TCP do servidor. O campo `Timeout` define o timeout utilizado para estabelecer a conexão.

Um timeout igual a zero não estabelece um timeout próprio para a conexão. Valores negativos são inválidos.

Exemplo:

```go
import "time"

config := memorydb.DialConfig{
    Address: "127.0.0.1:6380",
    Timeout: 5 * time.Second,
}

client, err := memorydb.DialWithConfig(config)
if err != nil {
    return err
}
defer client.Close()
```

A aplicação consumidora pode carregar essas configurações de variáveis de ambiente, arquivos ou qualquer outro mecanismo de configuração e injetá-las no driver. A biblioteca não assume essa responsabilidade.

As operações SET e DELETE exigem um `OperationID`, utilizado pelo servidor para identificar uma operação lógica e evitar sua execução duplicada enquanto o registro correspondente estiver retido.

O tipo `memorydb.OperationID` possui 16 bytes. A função `memorydb.NewOperationID()` gera um identificador aleatório utilizando `crypto/rand`.

A aplicação consumidora deve:

- Gerar um identificador novo para cada operação lógica.
- Reutilizar o mesmo identificador em novas tentativas da mesma operação.
- Manter os mesmos parâmetros da operação original ao reutilizar o identificador.
- Não gerar um novo identificador para contornar um resultado indeterminado.

### 5.4. Exemplo de utilização

```go
package main

import (
    "fmt"
    "log"

    memorydb "github.com/pescador95/memorydb/drivers/go"
)

func main() {
    client, err := memorydb.Dial("127.0.0.1:6380")
    if err != nil {
        log.Fatal(err)
    }
    defer client.Close()

    if err := client.Ping(); err != nil {
        log.Fatal(err)
    }

    setID, err := memorydb.NewOperationID()
    if err != nil {
        log.Fatal(err)
    }

    if err := client.Set(
        setID,
        "user:1",
        []byte("memorydb"),
    ); err != nil {
        log.Fatal(err)
    }

    value, found, err := client.Get("user:1")
    if err != nil {
        log.Fatal(err)
    }

    if !found {
        log.Fatal("chave não encontrada")
    }

    fmt.Printf("Valor: %s\n", value)

    deleteID, err := memorydb.NewOperationID()
    if err != nil {
        log.Fatal(err)
    }

    deleted, err := client.Delete(deleteID, "user:1")
    if err != nil {
        log.Fatal(err)
    }

    fmt.Printf("Removido: %t\n", deleted)
}
```

Cada operação mutável recebe seu próprio identificador. O `OperationID` do SET não deve ser reutilizado para o DELETE, pois são operações lógicas distintas.

### 5.5. Utilização com contexto

As variantes com `context.Context` permitem definir deadlines e cancelar operações.

```go
package main

import (
    "context"
    "fmt"
    "log"
    "time"

    memorydb "github.com/pescador95/memorydb/drivers/go"
)

func main() {
    ctx, cancel := context.WithTimeout(
        context.Background(),
        3*time.Second,
    )
    defer cancel()

    client, err := memorydb.DialContext(ctx, "127.0.0.1:6380")
    if err != nil {
        log.Fatal(err)
    }
    defer client.Close()

    if err := client.PingContext(ctx); err != nil {
        log.Fatal(err)
    }

    operationID, err := memorydb.NewOperationID()
    if err != nil {
        log.Fatal(err)
    }

    if err := client.SetContext(
        ctx,
        operationID,
        "user:1",
        []byte("memorydb"),
    ); err != nil {
        log.Fatal(err)
    }

    value, found, err := client.GetContext(ctx, "user:1")
    if err != nil {
        log.Fatal(err)
    }

    fmt.Printf("Encontrado: %t, valor: %s\n", found, value)
}
```

`DialContext` utiliza o contexto somente durante o estabelecimento da conexão. O contexto não fica associado ao client para controlar as operações posteriores.

Para controlar cada operação, utilize os métodos específicos que recebem contexto.

Quando for necessário combinar contexto e timeout explícito de conexão, utilize `DialContextWithConfig`:

```go
ctx, cancel := context.WithTimeout(
    context.Background(),
    10*time.Second,
)
defer cancel()

client, err := memorydb.DialContextWithConfig(
    ctx,
    memorydb.DialConfig{
        Address: "127.0.0.1:6380",
        Timeout: 5 * time.Second,
    },
)
if err != nil {
    return err
}
defer client.Close()
```

O contexto continua controlando o cancelamento e o deadline da tentativa de conexão, enquanto `DialConfig.Timeout` configura o timeout do dialer.

## 6. Semântica dos comandos

### 6.1. PING

Verifica se o servidor responde à solicitação.

Uma resposta válida contém o mesmo `request_id` da solicitação e o resultado `PongResult`.

O PING não comprova a disponibilidade de funcionalidades adicionais, persistência ou capacidade de processamento.

### 6.2. SET

Armazena um valor associado a uma chave. Se a chave já existir, o valor anterior será substituído.

Chaves são strings e valores são bytes. O armazenamento realiza uma cópia dos bytes recebidos.

O comando SET exige um `OperationID` de exatamente 16 bytes.

O servidor utiliza o identificador e uma impressão digital dos parâmetros da operação para reconhecer novas tentativas da mesma operação lógica.

O campo `ttl_ms` existe no contrato Protobuf, mas a implementação atual não oferece expiração por TTL:

- `ttl_ms = 0`: armazenamento sem expiração.
- `ttl_ms > 0`: retorna `UNSUPPORTED_FEATURE`.

O valor de TTL faz parte dos parâmetros considerados na identificação da operação. Uma tentativa com o mesmo `OperationID`, mas com parâmetros diferentes, é rejeitada como conflito.

### 6.3. GET

Consulta o valor associado a uma chave.

O resultado contém:

- `found`: indica se a chave existe.
- `value`: bytes armazenados quando a chave existe.

Uma chave existente com valor vazio retorna `found=true`. Uma chave inexistente retorna `found=false`.

Não utilize somente o tamanho do valor para determinar se uma chave existe.

GET não utiliza o mecanismo de idempotência por `OperationID`.

### 6.4. DELETE

Remove uma chave do armazenamento.

O comando DELETE exige um `OperationID` de exatamente 16 bytes.

O resultado `deleted` informa se uma chave foi efetivamente removida.

Excluir uma chave inexistente não é erro de aplicação: a operação retorna sucesso com `deleted=false`.

O servidor utiliza o `OperationID` e os parâmetros da operação para reconhecer novas tentativas e evitar a execução duplicada da mutação.

### 6.5. Sequência lógica

```text
PING

SET operation_id=<16 bytes>
    key="user:1"
    value=bytes("memorydb")
    ttl_ms=0

GET key="user:1"
    found=true
    value=bytes("memorydb")

DELETE operation_id=<16 bytes>
    key="user:1"
    deleted=true

GET key="user:1"
    found=false
```

Essa representação ilustra a sequência lógica dos comandos. Não é um formato de texto ou JSON aceito diretamente pelo servidor.

## 7. Protocolo de comunicação

O servidor não oferece API HTTP ou REST para executar operações de armazenamento. Os comandos de dados são enviados por TCP utilizando frames com payload Protobuf.

O projeto também disponibiliza endpoints HTTP independentes para health e métricas operacionais. Esses endpoints não substituem o protocolo TCP nem oferecem operações KV.

A comunicação de dados utiliza:

1. Conexão TCP.
2. Frame com prefixo de tamanho.
3. Payload serializado em Protocol Buffers.
4. Solicitação e resposta correlacionadas por `request_id`.

O contrato externo está definido em:

`protocol/proto/memorydb/v1/memorydb.proto`

### 7.1. Estrutura do frame

| Campo | Tamanho | Descrição |
|---|---:|---|
| Prefixo | 4 bytes | Tamanho do payload como `uint32` Big Endian |
| Payload | 1 byte a 1 MiB | Mensagem Protobuf serializada |

O prefixo informa somente o tamanho do payload, sem incluir os quatro bytes do próprio prefixo.

O payload máximo permitido é de 1 MiB. Frames com tamanho zero são inválidos.

Como TCP é um fluxo de bytes, uma mensagem pode ser recebida em partes. O transporte implementa leitura completa do frame e trata escritas parciais.

O framing é independente de Protobuf. A serialização é responsabilidade do codec utilizado pelo servidor e pelo driver.

### 7.2. Envelope Protobuf

Uma solicitação possui:

- `request_id`: identificador da tentativa de comunicação.
- `command`: um dos comandos suportados.

Uma resposta possui:

- `request_id`: identificador correspondente à solicitação.
- `success`: indica sucesso ou rejeição.
- `result`: resultado do comando ou erro estruturado.

O `request_id` é utilizado para correlação entre solicitação e resposta. Ele não funciona como chave de idempotência.

Nas operações SET e DELETE, o campo `operation_id` identifica a operação lógica.

| Identificador | Finalidade | Comportamento em uma nova tentativa |
|---|---|---|
| `request_id` | Correlacionar solicitação e resposta | Novo identificador para cada tentativa |
| `operation_id` | Identificar uma operação lógica mutável | Reutilizar o mesmo identificador |

O `operation_id` possui exatamente 16 bytes e é obrigatório para SET e DELETE.

O servidor calcula uma impressão digital dos parâmetros da operação. Com isso:

- Mesmo `operation_id` e mesmos parâmetros: a resposta anterior é reproduzida, quando o registro está retido.
- Mesmo `operation_id` e parâmetros diferentes: a solicitação é rejeitada com `OPERATION_ID_CONFLICT`.
- Identificador ausente ou com tamanho inválido: a solicitação é rejeitada com `INVALID_OPERATION_ID`.

A deduplicação não é realizada pelo `request_id`.

### 7.3. Clientes em outras linguagens

O protocolo e o schema Protobuf são independentes da linguagem.

Um cliente em outra linguagem pode implementar o mesmo contrato, desde que respeite:

- O framing TCP.
- O prefixo de tamanho em Big Endian.
- O limite máximo do payload.
- A serialização Protobuf.
- Os tipos de solicitação e resposta.
- A correlação por `request_id`.
- O campo `operation_id` de 16 bytes obrigatório em SET e DELETE.
- A semântica de idempotência e os códigos de erro correspondentes.

A implementação de um cliente compatível com o protocolo deve preservar o mesmo `operation_id` em novas tentativas da mesma operação lógica.

A existência do contrato não significa que já exista um driver implementado e validado para todas as linguagens.

## 8. Idempotência e OperationID

### 8.1. Finalidade

A idempotência server-side permite que o servidor reconheça tentativas repetidas de uma mesma operação mutável.

O mecanismo está disponível para SET e DELETE. PING e GET não utilizam esse mecanismo.

O objetivo é reduzir o risco de execução duplicada quando uma aplicação não recebe a resposta de uma operação e precisa tentar novamente. A idempotência não representa persistência nem garantia de execução exatamente uma vez diante de falhas ou reinicializações.

### 8.2. Identificador da operação

O `OperationID` possui exatamente 16 bytes.

O driver Go disponibiliza:

```go
operationID, err := memorydb.NewOperationID()
if err != nil {
    return err
}
```

Cada operação lógica deve receber um identificador próprio. Uma nova tentativa da mesma operação deve utilizar o mesmo identificador e os mesmos parâmetros originais.

Não gere um novo identificador para repetir uma operação cujo resultado anterior seja desconhecido.

### 8.3. Impressão digital da operação

O servidor calcula uma impressão digital dos parâmetros relevantes da operação utilizando SHA-256 e um esquema versionado.

Para SET, são considerados:

- Tipo da operação.
- Chave.
- Valor.
- TTL informado.

Para DELETE, são considerados:

- Tipo da operação.
- Chave.

O `OperationID` identifica a operação lógica, mas não substitui a validação de seus parâmetros. Ele não faz parte da impressão digital.

A impressão digital permite detectar a reutilização incompatível de um identificador.

### 8.4. Regras de deduplicação

| Situação | Comportamento |
|---|---|
| Mesmo ID e mesmos parâmetros | Reproduz a resposta armazenada |
| Mesmo ID e parâmetros diferentes | Rejeita com `OPERATION_ID_CONFLICT` |
| ID ausente ou tamanho inválido | Rejeita com `INVALID_OPERATION_ID` |
| Operação original ainda em andamento | A nova tentativa aguarda a conclusão e recebe resultado equivalente |
| Capacidade esgotada | Rejeita novas operações com `IDEMPOTENCY_CAPACITY_REACHED` |

Quando uma operação duplicada é reconhecida, o servidor não executa novamente a mutação.

A resposta reproduzida utiliza o `request_id` da tentativa atual, preservando a correlação entre a solicitação e a resposta na conexão atual.

### 8.5. Retenção e capacidade

A configuração padrão do mecanismo possui:

| Parâmetro | Valor padrão |
|---|---:|
| Tamanho do `OperationID` | 16 bytes |
| Retenção de operações concluídas | 24 horas |
| Capacidade de registros | 100.000 operações |

A retenção de 24 horas começa após a conclusão da operação.

Operações em andamento não expiram enquanto estiverem sendo executadas.

A capacidade considera tanto operações em andamento quanto operações concluídas ainda retidas.

Os parâmetros de retenção, capacidade e orçamento lógico podem ser alterados por variáveis de ambiente no servidor:

| Variável | Padrão no perfil `mid` | Descrição |
|---|---:|---|
| `MEMORYDB_IDEMPOTENCY_MAX_ENTRIES` | `100000` | Capacidade máxima de registros |
| `MEMORYDB_IDEMPOTENCY_CAPACITY` | Alias legado | Alias compatível com o nome canônico |
| `MEMORYDB_IDEMPOTENCY_MEMORY_BUDGET` | 15% do orçamento do processo | Orçamento lógico de memória |
| `MEMORYDB_IDEMPOTENCY_RETENTION` | `24h` | Tempo de retenção dos registros concluídos |

Exemplo:

```bash
MEMORYDB_IDEMPOTENCY_RETENTION=48h \
MEMORYDB_IDEMPOTENCY_MAX_ENTRIES=200000 \
go run ./cmd/memorydb
```

As durações aceitam os formatos reconhecidos por `time.ParseDuration`. A capacidade deve ser um inteiro positivo. Se o nome canônico e o alias legado forem informados simultaneamente, os valores precisam ser iguais.

Variáveis ausentes ou vazias utilizam os valores padrão. Valores explicitamente informados, mas inválidos ou não positivos, impedem a inicialização do servidor.

Quando a capacidade está esgotada:

- Novos identificadores são rejeitados.
- A operação não é executada.
- O identificador rejeitado não é reservado.
- Uma nova tentativa poderá ser realizada quando houver capacidade disponível.

O servidor não remove antecipadamente registros válidos apenas para liberar espaço.

Os valores apresentados são os padrões da implementação atual, podendo ser alterados pelas variáveis de ambiente do servidor. Não existe, nesta etapa, uma API pública do driver para modificar a configuração do Executor.

### 8.6. Erros relacionados à idempotência

| Código | Significado |
|---|---|
| `INVALID_OPERATION_ID` | Identificador ausente ou com tamanho diferente de 16 bytes |
| `OPERATION_ID_CONFLICT` | Identificador já utilizado com parâmetros diferentes |
| `IDEMPOTENCY_CAPACITY_REACHED` | Capacidade de registros esgotada |
| `OPERATION_OUTCOME_UNKNOWN` | O servidor não consegue determinar o resultado da execução |

O código `OPERATION_OUTCOME_UNKNOWN` é um erro estruturado do protocolo, retornado pelo servidor. Ele não deve ser confundido com o tipo `OperationOutcomeUnknownError` do driver Go, que representa uma falha observada pelo cliente ao não conseguir confirmar o resultado da comunicação.

### 8.7. Limites da garantia

O mecanismo oferece deduplicação enquanto o registro da operação permanece retido na memória da instância.

Não existe persistência dos registros de idempotência. Consequentemente:

- Uma reinicialização elimina o histórico de operações.
- Após a expiração do registro, o mesmo identificador poderá ser tratado como uma nova operação.
- Uma operação cujo resultado permaneça indeterminado pode manter seu registro ocupando capacidade.
- Não existe garantia de execução exatamente uma vez diante de crash, reinicialização ou perda do estado em memória.

A garantia é limitada à prevenção de execuções duplicadas para o mesmo `OperationID` enquanto o registro correspondente permanece disponível na mesma instância.

## 9. Concorrência e ciclo de vida do client

O driver Go permite que uma instância de `Client` seja compartilhada entre goroutines.

Entretanto, as operações são serializadas por conexão. Uma operação precisa terminar antes que outra utilize a mesma conexão.

Características:

- O servidor atende múltiplas conexões simultaneamente.
- O servidor limita a quantidade de conexões TCP simultâneas admitidas.
- O driver permite chamadas concorrentes sobre o mesmo client.
- As operações em uma mesma conexão são executadas sequencialmente.
- Não há multiplexação de múltiplas solicitações simultâneas na mesma conexão.
- O driver não oferece pool de conexões integrado.

O client possui três estados internos:

| Estado | Comportamento |
|---|---|
| `open` | Disponível para executar operações |
| `closed` | Encerrado por `Close()` |
| `failed` | Invalidado após falha de comunicação ou protocolo |

Clientes nos estados `closed` e `failed` não devem ser reutilizados.

Após uma falha que invalide o client, crie uma nova conexão com `Dial`, `DialContext`, `DialWithConfig` ou `DialContextWithConfig`.

A idempotência server-side não altera o comportamento de serialização das operações na conexão. Ela permite reconhecer novas tentativas de uma operação lógica mesmo quando realizadas por uma nova conexão, desde que o registro correspondente ainda esteja retido na mesma instância do servidor.

## 10. Tratamento de erros

O driver diferencia erros estruturados retornados pelo servidor de falhas de comunicação observadas pelo cliente.

### 10.1. ServerError

`ServerError` representa um erro estruturado recebido do servidor.

O tipo disponibiliza:

- `Code`: código do erro.
- `Message`: descrição do erro.

Exemplos de códigos utilizados pela implementação:

| Código | Significado |
|---|---|
| `INVALID_REQUEST` | Solicitação inválida ou comando ausente/não suportado |
| `INVALID_ARGUMENT` | Argumento inválido, como chave vazia |
| `UNSUPPORTED_FEATURE` | Funcionalidade não suportada, como TTL positivo |
| `INVALID_OPERATION_ID` | Identificador de operação inválido |
| `OPERATION_ID_CONFLICT` | Reutilização de identificador com parâmetros diferentes |
| `IDEMPOTENCY_CAPACITY_REACHED` | Capacidade de registros de idempotência esgotada |
| `OPERATION_OUTCOME_UNKNOWN` | Resultado da execução não pode ser determinado |

Quando o servidor retorna uma resposta estruturada de erro, o driver disponibiliza `ServerError` e não invalida automaticamente a conexão.

### 10.2. OperationOutcomeUnknownError

`OperationOutcomeUnknownError` é um tipo de erro do driver Go. Ele representa uma situação em que o cliente não consegue determinar se o servidor executou a operação.

Pode ocorrer quando:

- O cliente envia um comando e a conexão é interrompida antes de receber a resposta.
- O contexto é cancelado durante uma operação de I/O.
- O servidor executa o comando, mas a resposta não chega ao cliente.
- A resposta recebida não pode ser validada ou correlacionada com a solicitação.

O erro disponibiliza:

- `RequestID`: identificador da solicitação.
- `Cause`: causa da interrupção ou falha.

O tipo implementa `Unwrap()`, permitindo utilizar `errors.Is` e `errors.As`.

Exemplo:

```go
var outcomeErr *memorydb.OperationOutcomeUnknownError
if errors.As(err, &outcomeErr) {
    log.Printf(
        "Resultado desconhecido para request %d: %v",
        outcomeErr.RequestID,
        outcomeErr.Cause,
    )
}
```

Para esse exemplo, inclua os pacotes `errors` e `log` nos imports.

**Atenção:** um resultado indeterminado não significa que o servidor deixou de executar o comando. O comando pode ter sido executado, mesmo que o cliente não tenha recebido a confirmação.

O `request_id` não permite consultar o resultado anterior nem impede a execução duplicada de comandos.

Para SET e DELETE, o MemoryDB oferece idempotência server-side por meio do `operation_id`. Quando o resultado de uma dessas operações for desconhecido, o consumidor pode realizar uma nova tentativa utilizando:

- Uma nova conexão com o servidor, caso o client anterior tenha sido invalidado.
- O mesmo `OperationID` utilizado na tentativa original.
- Os mesmos parâmetros da operação original.

Se o servidor ainda possuir o registro, reconhecerá a operação duplicada e reproduzirá a resposta armazenada, sem executar novamente a mutação.

Essa recuperação depende de o registro original continuar disponível na memória da mesma instância. A retenção padrão é de 24 horas após a conclusão, podendo ser alterada pela configuração do servidor. Os registros são perdidos em caso de reinicialização.

O driver não executa retry automático. A geração e a reutilização do `OperationID` são responsabilidade da aplicação consumidora.

**Importante:** não gere um novo `OperationID` para repetir uma operação cujo resultado seja desconhecido. Um novo identificador representa uma nova operação lógica e não oferece a proteção contra duplicação da tentativa anterior.

### 10.3. Cancelamento e falhas de comunicação

O comportamento do driver depende do momento da interrupção:

| Situação | Comportamento |
|---|---|
| Falha ao estabelecer conexão | Retorna erro na inicialização |
| Erro estruturado do servidor | Retorna `ServerError`; client não é invalidado automaticamente |
| Cancelamento enquanto aguarda acesso à conexão | Operação cancelada; conexão preservada |
| Falha de comunicação durante I/O | Client passa para `failed`; resultado pode ser desconhecido |
| Cancelamento durante I/O | Conexão encerrada; client passa para `failed` |
| Resposta inválida ou incompatível | Client é invalidado; resultado pode ser desconhecido |
| Uso após `Close()` | Operação rejeitada |
| Uso após falha de comunicação | Operação rejeitada |

Depois de uma falha de comunicação ou cancelamento durante I/O, não reutilize o client.

## 11. Erros comuns e diagnóstico

| Situação | Causa provável | Ação recomendada |
|---|---|---|
| Servidor não está ativo | Processo não iniciado ou encerrado | Inicie o servidor e verifique o endereço |
| Conexão recusada | Endereço ou porta incorretos, ou serviço indisponível | Confira `MEMORYDB_ADDR` e `MEMORYDB_CLIENT_ADDR` |
| Porta ocupada | Outro processo está utilizando a porta | Escolha outra porta ou encerre o processo conflitante |
| Configuração de endereço inválida | Endereço informado incorretamente | Confira `MEMORYDB_ADDR` ou `MEMORYDB_CLIENT_ADDR` |
| Timeout de conexão inválido | Valor inválido ou não positivo | Confira `MEMORYDB_DIAL_TIMEOUT` |
| Timeout de shutdown inválido | Duração inválida ou não positiva | Confira `MEMORYDB_SHUTDOWN_TIMEOUT` |
| Timeout de leitura inválido | Duração inválida ou não positiva | Confira `MEMORYDB_READ_TIMEOUT` |
| Timeout de escrita inválido | Duração inválida ou não positiva | Confira `MEMORYDB_WRITE_TIMEOUT` |
| Endereço HTTP de health inválido | Endereço informado incorretamente | Confira `MEMORYDB_HEALTH_ADDR` |
| Endereço HTTP de métricas inválido | Endereço informado incorretamente | Confira `MEMORYDB_METRICS_ADDR` |
| Nível de log inválido | Valor não reconhecido | Confira `MEMORYDB_LOG_LEVEL` |
| Limite de conexões inválido | Valor não inteiro ou não positivo | Confira `MEMORYDB_MAX_CONNECTIONS` e o perfil de recursos |
| Configuração de recursos inválida | Perfil, quantidade, orçamento ou override inconsistente | Confira `MEMORYDB_RESOURCE_PROFILE` e as variáveis de recursos em `RECURSOS.md` |
| Recursos insuficientes | Preset ou perfil customizado excede CPU/memória detectados | Escolha um perfil menor ou ajuste os valores customizados |
| Limite de requisições em processamento atingido | Limite de admissão simultânea foi atingido | Ajuste `MEMORYDB_MAX_IN_FLIGHT_REQUESTS` considerando o orçamento de processamento |
| Orçamento lógico de processamento atingido | Reserva de frame/buffers não cabe no orçamento disponível | Revise `MEMORYDB_PROCESSING_MEMORY_BUDGET`, o tamanho de frame e o número de requisições em processamento |
| Conexão fechada ao atingir limite | Número máximo de conexões simultâneas atingido | Verifique a utilização de conexões e ajuste o limite, se necessário |
| Timeout de leitura ou escrita | Operação de I/O excedeu seu prazo | Verifique a comunicação e os tempos de resposta do cliente |
| Configuração de retenção inválida | Duração inválida ou não positiva | Confira `MEMORYDB_IDEMPOTENCY_RETENTION` |
| Capacidade de idempotência inválida | Valor não inteiro ou não positivo | Confira `MEMORYDB_IDEMPOTENCY_MAX_ENTRIES` ou o alias `MEMORYDB_IDEMPOTENCY_CAPACITY` |
| Chave vazia | SET, GET ou DELETE recebeu uma chave vazia | Envie uma chave não vazia |
| TTL positivo | Funcionalidade ainda não implementada | Utilize `ttl_ms = 0` |
| OperationID inválido | Identificador ausente ou diferente de 16 bytes | Gere um identificador com `memorydb.NewOperationID()` |
| OperationID em conflito | Mesmo identificador utilizado com parâmetros diferentes | Confira os parâmetros; use outro identificador somente para uma nova operação lógica |
| Capacidade de idempotência esgotada | Limite de registros atingido | Aguarde a expiração de registros concluídos antes de tentar novamente |
| Orçamento lógico de idempotência atingido | Reserva da entrada ou resposta não cabe no orçamento | Revise `MEMORYDB_IDEMPOTENCY_MEMORY_BUDGET` e o perfil de recursos |
| Frame com tamanho zero | Payload inválido | Envie um payload Protobuf válido |
| Frame maior que 1 MiB | Payload excede o limite do transporte | Reduza o tamanho da mensagem |
| Frame incompleto | A mensagem não foi transmitida integralmente | Confira o tamanho declarado e o envio dos bytes |
| Payload Protobuf inválido | Serialização incompatível ou mensagem malformada | Confira o schema e a serialização |
| Chave inexistente em GET | Chave não está armazenada | Verifique `found`; isso não representa erro |
| DELETE de chave inexistente | Chave não estava armazenada | Verifique `deleted`; isso não representa erro |
| Contexto cancelado antes do I/O | Cancelamento ou deadline antes do início da comunicação | Verifique o prazo e o estado do contexto |
| Contexto cancelado durante I/O | Comunicação interrompida | Crie outro client; para SET ou DELETE, reutilize o mesmo `OperationID` e os mesmos parâmetros |
| `OperationOutcomeUnknownError` | Cliente não conseguiu confirmar o resultado | Para SET ou DELETE, considere uma nova tentativa com o mesmo `OperationID` e parâmetros, desde que o registro ainda possa estar retido |
| Client fechado ou com falha | Ciclo de vida encerrado ou conexão invalidada | Crie um novo client |
| Endpoint `/metrics` indisponível | Servidor de métricas desabilitado ou endereço incorreto | Confira `MEMORYDB_METRICS_ADDR` e a configuração de rede |
| Métricas não acessíveis externamente | Endpoint vinculado ao loopback | Configure explicitamente o endereço e proteja a exposição na infraestrutura |

Erros de framing e decodificação não são necessariamente convertidos em `ErrorResult`. Em geral, eles encerram o processamento da conexão.

Erros de conexão podem apresentar mensagens específicas do sistema operacional.

## 12. Limitações conhecidas

A implementação atual possui as seguintes limitações:

- **Sem persistência:** os valores são perdidos quando o processo termina ou reinicia.
- **Sem TTL:** valores positivos de `ttl_ms` são rejeitados.
- **Sem autenticação:** clientes que alcançam o servidor podem tentar executar comandos.
- **Sem autorização:** não há controle de permissões por cliente ou operação.
- **Sem TLS:** a comunicação não é criptografada.
- **Sem isolamento por tenant:** clientes da mesma instância compartilham o armazenamento.
- **Limite de frame:** payload máximo de 1 MiB.
- **Sem timeout de inatividade independente:** não existe uma configuração específica para inatividade. O timeout de leitura também limita o tempo de espera pelo próximo frame; uma conexão sem novas solicitações poderá ser encerrada quando esse prazo expira.
- **Sem limite de requisições por conexão:** o limite de conexões TCP não representa uma cota de operações.
- **Sem controle de taxa:** não existe limitação de requisições por cliente.
- **Sem multiplexação:** o driver Go executa uma operação por vez em cada conexão.
- **Sem pool de conexões integrado:** o driver não gerencia um conjunto de conexões.
- **Sem reconexão automática:** conexões interrompidas não são restabelecidas automaticamente.
- **Sem retry automático:** comandos não são repetidos após falhas de comunicação. A aplicação consumidora controla novas tentativas.
- **Idempotência limitada:** o mecanismo está disponível somente para SET e DELETE.
- **Retenção de idempotência:** registros concluídos são mantidos por 24 horas por padrão, com possibilidade de configuração por variável de ambiente.
- **Capacidade de idempotência:** o perfil `mid` permite até 100.000 registros por instância, incluindo operações em andamento. O limite pode ser alterado por `MEMORYDB_IDEMPOTENCY_MAX_ENTRIES` (ou pelo alias legado `MEMORYDB_IDEMPOTENCY_CAPACITY`).
- **Sem persistência da idempotência:** os registros são mantidos somente em memória e são perdidos quando o processo termina ou reinicia.
- **Sem garantia após expiração:** depois da remoção de um registro expirado, o mesmo `OperationID` poderá ser tratado como uma nova operação.
- **Sem garantia de execução exatamente uma vez:** a proteção contra duplicação é limitada à existência do registro na memória da instância.
- **Resultado indeterminado:** uma interrupção durante a comunicação pode impedir que o cliente saiba se o comando foi executado.
- **Sem API pública de configuração do Executor no driver:** os parâmetros de idempotência são configurados no startup do servidor por meio do pacote `server/resources` e variáveis de ambiente.
- **Sem configuração automática por ambiente no driver:** a biblioteca recebe endereço e timeout explicitamente. A aplicação consumidora é responsável por obter e fornecer esses valores.
- **Sem API HTTP ou REST para operações KV:** o protocolo de dados disponível é TCP com framing e Protobuf. Os endpoints HTTP existentes são destinados a health e métricas.
- **Métricas sem autenticação ou TLS nativos:** o endpoint Prometheus não oferece controles próprios de autenticação ou criptografia. A exposição externa exige proteção na infraestrutura.
- **Sem dashboards ou alertas integrados:** o MemoryDB expõe métricas, mas não instala nem configura automaticamente Prometheus, Grafana ou regras de alerta.
- **Sem integração de logs com backend:** os logs são enviados a stdout. Coleta, retenção, rotação e encaminhamento são responsabilidades do ambiente de execução.
- **Tracing local opcional:** com `MEMORYDB_TRACE_STDOUT=true`, o servidor emite um span por frame que chega ao processamento, com operação e resultado, sem chaves ou valores. A leitura do frame não faz parte da duração do span. O envio opcional por OTLP/HTTP exporta esses mesmos spans para um receptor configurado pelo operador. Ainda não há propagação de contexto entre cliente e servidor.
- **Runtime não é RSS:** `go_*` inclui heap, goroutines e GC, mas não informa RSS ou CPU do processo. `memorydb_*` continua representando somente a contabilização lógica dos componentes.
- **Sem driver Java implementado e validado nesta etapa:** a integração Java não faz parte do escopo funcional atual.

Os timeouts de leitura e escrita, os limites de conexões e requisições em processamento e os orçamentos lógicos por componente são mecanismos implementados. Eles reduzem alguns riscos operacionais, mas não substituem controles de taxa por cliente, isolamento por cliente ou limites rígidos de CPU e memória do processo.

A configuração `ProcessMemoryBudget` não limita diretamente o heap ou RSS. `Runtime.MemoryBudget` ainda não é aplicado por `GOMEMLIMIT`, e a capacidade de CPU não configura `GOMAXPROCS` nem afinidade de CPU.

As métricas de memória do Storage, da idempotência e do processamento representam contabilização lógica. Elas não devem ser interpretadas como medição do consumo real de memória do processo.

O encerramento forçado fecha as conexões TCP ainda ativas quando o contexto expira. O servidor não aguarda indefinidamente a conclusão das goroutines dos handlers. Esse mecanismo interrompe operações de I/O TCP bloqueadas, mas não representa cancelamento genérico de operações que eventualmente sejam executadas fora do I/O TCP.

Não utilize o MemoryDB como armazenamento durável nem exponha o serviço ou o endpoint de métricas a redes não confiáveis enquanto os mecanismos de segurança necessários não estiverem implementados.

## 13. Perguntas frequentes

### Os dados ficam disponíveis para mais de um cliente?

Sim. Clientes conectados à mesma instância utilizam o mesmo armazenamento em memória. Cada processo do servidor possui seu próprio Storage. Instâncias independentes não compartilham automaticamente os dados.

### Os dados continuam disponíveis após reiniciar?

Não. O armazenamento atual é exclusivamente em memória. Os registros de idempotência também são perdidos quando o processo termina ou reinicia.

### Posso utilizar TTL?

Ainda não. O campo `ttl_ms` está presente no contrato Protobuf, mas valores positivos são rejeitados. Utilize zero.

### O servidor oferece API REST?

Não para operações de armazenamento. A implementação atual utiliza TCP com frames de tamanho prefixado e payload Protobuf. Os endpoints HTTP disponíveis são destinados a health e métricas operacionais.

### Posso enviar JSON diretamente pelo TCP?

Não. O servidor espera frames contendo mensagens serializadas conforme o contrato Protobuf.

### Posso utilizar outro cliente além do Go?

Sim, desde que o cliente implemente corretamente o framing TCP e o contrato Protobuf. Para SET e DELETE, também é necessário enviar um `operation_id` de 16 bytes e respeitar as regras de idempotência.

Isso não significa que já exista um driver pronto para todas as linguagens.

### Posso cancelar uma operação?

Sim. O driver Go disponibiliza métodos com `context.Context`.

Se o cancelamento ocorrer enquanto o client aguarda para iniciar uma operação, a conexão permanece disponível. Se ocorrer durante a comunicação de rede, a conexão é encerrada porque o resultado da operação pode ser desconhecido.

Para SET e DELETE, uma nova tentativa pode utilizar o mesmo `OperationID` e os mesmos parâmetros da operação original, desde que o registro ainda esteja retido.

### O contexto de DialContext controla as operações posteriores?

Não. Ele controla somente o estabelecimento da conexão. Para controlar operações posteriores, utilize `PingContext`, `SetContext`, `GetContext` ou `DeleteContext`.

### Posso configurar o timeout de conexão pelo driver?

Sim. Utilize `DialConfig` com `DialWithConfig` ou `DialContextWithConfig`.

O driver não lê variáveis de ambiente automaticamente. A aplicação consumidora deve obter o valor desejado e fornecê-lo na configuração.

### O driver reconecta automaticamente?

Não. Após falha de comunicação ou cancelamento durante I/O, é necessário criar um novo client.

### Posso executar várias operações simultaneamente no mesmo client?

As chamadas podem partir de goroutines diferentes, mas o driver serializa as operações na mesma conexão. O servidor atende múltiplas conexões simultaneamente, respeitando o limite configurado de conexões admitidas.

### O que é OperationID?

É um identificador de 16 bytes utilizado para reconhecer uma operação lógica nas operações SET e DELETE. O driver disponibiliza `memorydb.NewOperationID()` para gerar identificadores. Cada operação lógica deve possuir seu próprio identificador.

### Preciso gerar um novo OperationID a cada tentativa?

Não. Para repetir uma operação cujo resultado seja desconhecido, reutilize o mesmo identificador e os mesmos parâmetros da tentativa original. Gere um novo identificador somente para uma nova operação lógica.

### Por quanto tempo o servidor mantém um OperationID?

O servidor mantém os registros de operações concluídas por 24 horas por padrão. Esse período pode ser alterado por `MEMORYDB_IDEMPOTENCY_RETENTION`.

Operações em andamento não expiram enquanto estiverem sendo executadas.

### Existe limite de OperationIDs?

Sim. No perfil `mid`, a capacidade é de 100.000 registros por instância, incluindo operações em andamento. O limite pode ser alterado por `MEMORYDB_IDEMPOTENCY_MAX_ENTRIES`; `MEMORYDB_IDEMPOTENCY_CAPACITY` permanece como alias legado.

Quando a capacidade está esgotada, novas operações são rejeitadas até que haja espaço disponível. O identificador rejeitado não é reservado.

### O que acontece quando a capacidade de idempotência está esgotada?

O servidor rejeita novas operações com `IDEMPOTENCY_CAPACITY_REACHED`, sem executar a mutação e sem reservar o identificador rejeitado. Uma nova tentativa poderá ser realizada quando houver capacidade disponível.

### GET e PING também são idempotentes?

Não utilizam o mecanismo de deduplicação por `OperationID`. Esse mecanismo está disponível somente para SET e DELETE.

### O que acontece se reutilizar um OperationID com parâmetros diferentes?

O servidor rejeita a operação com `OPERATION_ID_CONFLICT`. O identificador não pode ser utilizado para representar operações lógicas diferentes enquanto seu registro estiver retido.

### A idempotência funciona após reiniciar o servidor?

Não. Os registros são mantidos somente em memória. Após reiniciar o processo, o servidor perde o histórico de operações e não consegue reconhecer identificadores utilizados anteriormente.

### O que significa OperationOutcomeUnknownError?

É um erro do driver Go que indica que o cliente não conseguiu confirmar se o servidor executou a operação.

Para SET e DELETE, a aplicação pode realizar uma nova tentativa utilizando o mesmo `OperationID` e os mesmos parâmetros da operação original. O servidor poderá reconhecer a duplicata e reproduzir a resposta anterior, desde que o registro ainda esteja retido. Utilize uma nova conexão se o client anterior tiver sido invalidado.

Não gere um novo `OperationID` para repetir a mesma operação lógica. Para PING e GET, não existe deduplicação por `OperationID`.

### O que significa OPERATION_OUTCOME_UNKNOWN?

É um código de erro estruturado do protocolo, retornado pelo servidor quando o mecanismo de execução não consegue determinar o resultado da operação. Não é o mesmo que o tipo `OperationOutcomeUnknownError` do driver, que representa a impossibilidade de o cliente confirmar o resultado da comunicação.

### O que acontece quando o servidor é encerrado?

O servidor fecha o listener e aguarda as conexões ativas, respeitando o timeout configurado por `MEMORYDB_SHUTDOWN_TIMEOUT`, cujo padrão é 10 segundos.

Se todas as conexões terminarem dentro do prazo, o shutdown é concluído normalmente.

Se o contexto expirar antes da conclusão, o servidor fecha as conexões ainda ativas e retorna o erro do contexto, associado a eventual erro no fechamento do listener. O fechamento interrompe operações de I/O TCP bloqueadas, mas o servidor não aguarda indefinidamente a conclusão das goroutines dos handlers.

O executável trata esse retorno como falha de shutdown e encerra pelo caminho de erro.

Os dados em memória e os registros de idempotência são perdidos quando o processo termina.

### O que acontece quando o limite de conexões é atingido?

O servidor fecha novas conexões que excederem `MEMORYDB_MAX_CONNECTIONS`.

O valor padrão é 1.024 conexões simultâneas. O limite pode ser alterado por variável de ambiente, desde que seja um inteiro positivo.

Esse limite não representa uma quantidade máxima de requisições por conexão.

### Como funcionam os timeouts de leitura e escrita?

O servidor aplica um deadline antes de cada operação de leitura e de escrita TCP.

Os padrões são:

- Leitura: 30 segundos.
- Escrita: 10 segundos.

Os valores podem ser alterados por `MEMORYDB_READ_TIMEOUT` e `MEMORYDB_WRITE_TIMEOUT`.

Esses prazos são individuais para cada operação de I/O. Não representam um timeout global para toda a conexão.

O timeout de leitura também limita o tempo de espera pelo próximo frame. Portanto, uma conexão que permaneça aberta sem enviar novas solicitações poderá ser encerrada quando esse prazo expirar.

Não existe, nesta etapa, uma configuração independente de timeout de inatividade.

### Como configurar o endereço do servidor e do cliente?

O servidor utiliza `MEMORYDB_ADDR`, cujo padrão é `:6380`.

O cliente de demonstração utiliza `MEMORYDB_CLIENT_ADDR`, cujo padrão é `127.0.0.1:6380`.

As variáveis são independentes. Quando o servidor utilizar um endereço diferente do padrão, configure o endereço correspondente no cliente.

### Como configurar o servidor HTTP de health?

O servidor HTTP de health utiliza `MEMORYDB_HEALTH_ADDR`, cujo padrão é `:8081`.

Os endpoints disponibilizados são `/livez` e `/readyz`.

### Como acessar as métricas Prometheus?

O servidor HTTP de métricas utiliza `MEMORYDB_METRICS_ADDR`, cujo padrão é `127.0.0.1:9090`.

O endpoint de exposição é `/metrics`.

Exemplo:

```bash
curl http://127.0.0.1:9090/metrics
```

O endereço padrão limita o acesso ao loopback do ambiente em que o servidor está executando. Para permitir acesso externo, configure explicitamente o endereço e proteja a exposição na infraestrutura.

A configuração com valor vazio desabilita o endpoint.

### As métricas mostram o consumo real de memória do processo?

Não. As métricas de memória do Storage, da idempotência e do processamento representam contabilização lógica dos componentes. Elas não medem diretamente heap Go, RSS ou consumo real de memória do processo ou container.

### Os logs são enviados automaticamente para o Prometheus ou Grafana?

Não. Logs e métricas são mecanismos independentes.

Os logs estruturados são enviados para stdout. As métricas são expostas em `/metrics`, no formato Prometheus. Coleta, retenção, dashboards, alertas e encaminhamento para backends externos devem ser configurados no ambiente de execução.

### Quais são os valores padrão das configurações?

| Configuração | Variável | Padrão |
|---|---|---:|
| Endereço do servidor | `MEMORYDB_ADDR` | `:6380` |
| Endereço HTTP de health | `MEMORYDB_HEALTH_ADDR` | `:8081` |
| Endereço HTTP de métricas | `MEMORYDB_METRICS_ADDR` | `127.0.0.1:9090` |
| Endereço do cliente de demonstração | `MEMORYDB_CLIENT_ADDR` | `127.0.0.1:6380` |
| Timeout de conexão do cliente | `MEMORYDB_DIAL_TIMEOUT` | `5s` |
| Timeout de shutdown | `MEMORYDB_SHUTDOWN_TIMEOUT` | `10s` |
| Timeout de leitura do servidor | `MEMORYDB_READ_TIMEOUT` | `30s` |
| Timeout de escrita do servidor | `MEMORYDB_WRITE_TIMEOUT` | `10s` |
| Nível mínimo dos logs | `MEMORYDB_LOG_LEVEL` | `INFO` |
| Perfil de recursos | `MEMORYDB_RESOURCE_PROFILE` | `mid` |
| Orçamento de memória do processo (`mid`) | `MEMORYDB_RESOURCE_MEMORY` | 1 GiB no preset; variável não definida, obrigatória apenas em `custom` |
| Capacidade de CPU (`mid`) | `MEMORYDB_RESOURCE_CPU` | 2.000m no preset; variável não definida, obrigatória apenas em `custom` |
| Máximo de conexões (`mid`) | `MEMORYDB_MAX_CONNECTIONS` | `1024` |
| Máximo de requisições em processamento (`mid`) | `MEMORYDB_MAX_IN_FLIGHT_REQUESTS` | `256` |
| Payload máximo do frame (`mid`) | `MEMORYDB_MAX_FRAME_PAYLOAD_SIZE` | `256KiB` |
| Máximo de registros de idempotência (`mid`) | `MEMORYDB_IDEMPOTENCY_MAX_ENTRIES` | `100000` |
| Retenção de idempotência | `MEMORYDB_IDEMPOTENCY_RETENTION` | `24h` |

Variáveis ausentes ou vazias utilizam seus respectivos padrões, observadas as regras específicas de cada configuração. Valores explicitamente informados, mas inválidos, provocam erro de configuração.

Para executar os testes automatizados, também é necessário ter Bash disponível no ambiente.

### Quais são os perfis de recursos disponíveis?

`low`, `mid` e `high` são presets fixos; `auto` calcula os limites com base nos recursos detectados; `custom` recebe CPU e orçamento de memória explicitamente. O perfil padrão é `mid`. Consulte o [guia de recursos](../tecnica/RECURSOS.md).

### O orçamento de memória limita o RSS do processo?

Não. `ProcessMemoryBudget` é um orçamento lógico dividido entre Storage, Idempotência, Processamento e Runtime. Alguns componentes aplicam contabilização lógica; a parcela Runtime não é aplicada por `GOMEMLIMIT`, e o orçamento não é um hard limit de heap ou RSS.

### O MemoryDB detecta limites de containers?

No Linux, a detecção considera limites aplicáveis de cgroups v1 e v2, incluindo hierarquia de ancestrais. No Windows, a implementação atual consulta os recursos do host, mas não detecta limites de Windows Job Objects.

### A capacidade de CPU configurada limita o uso de CPU?

Não. A capacidade é usada para dimensionamento e validação. Ela não altera `GOMAXPROCS` nem configura afinidade ou quota de CPU no sistema operacional.

## 14. Executar testes e validar o projeto

O MemoryDB disponibiliza scripts para executar os testes automatizados e as verificações técnicas nos módulos Go do projeto.

Na raiz do repositório, execute:

```bash
bash scripts/test/local.sh
```

Esse comando executa o pipeline completo, composto pelas seguintes etapas:

1. **format:** verifica a formatação dos arquivos Go com `gofmt`.
2. **vet:** executa análise estática com `go vet`.
3. **unit:** executa os testes unitários.
4. **race:** executa os testes com detector de condições de corrida.
5. **build:** verifica a compilação dos módulos.
6. **coverage:** executa os testes e gera relatórios de cobertura.
7. **uncovered:** identifica arquivos e blocos de código não cobertos pelos testes.

O pipeline percorre os **sete módulos Go** do workspace e interrompe a execução quando alguma etapa falha.

### 14.1. Executar uma etapa específica

Também é possível executar cada etapa individualmente:

```bash
bash scripts/test/local.sh format
bash scripts/test/local.sh vet
bash scripts/test/local.sh unit
bash scripts/test/local.sh race
bash scripts/test/local.sh build
bash scripts/test/local.sh coverage
bash scripts/test/local.sh uncovered
```

Para consultar os comandos disponíveis:

```bash
bash scripts/test/local.sh help
```

### 14.2. Relatórios de cobertura

A etapa `coverage` gera os perfis de cobertura dos módulos no diretório `coverage/` e um relatório HTML do servidor:

```text
coverage/server.html
```

A etapa `uncovered` utiliza os perfis existentes para identificar blocos não cobertos. Ela não executa os testes novamente.

Para obter resultados atualizados, execute `coverage` antes de `uncovered`.

Os relatórios são artefatos locais de execução e não devem ser versionados no Git.

### 14.3. Documentação dos testes

O detalhamento dos comandos, módulos verificados, critérios de validação e interpretação dos resultados está disponível no [Guia de testes](../tecnica/TESTES.md). A pipeline de integração Kubernetes também está documentada nesse guia e pode ser executada com `bash scripts/test/kubernetes.sh`.

## 15. Executar MemoryDB no Kubernetes local

O repositório inclui manifests Kustomize em `deploy/kubernetes/` e scripts de integração em `scripts/test/kubernetes/`. O ambiente de referência é um cluster Kind chamado `memorydb`, com contexto `kind-memorydb`.

### 15.1. Preparar o ambiente

Prepare Docker Engine, Kind e kubectl conforme o [guia de scripts](../../scripts/README.md). Confira o cluster:

```bash
kubectl --context kind-memorydb cluster-info
kubectl --context kind-memorydb get nodes -o wide
```

### 15.2. Construir e carregar a imagem

Na raiz do repositório:

```bash
bash scripts/test/kubernetes.sh image
```

O script constrói `memorydb:local` usando o Dockerfile da raiz e carrega a imagem no cluster Kind. O build utiliza Go `1.27.4` como argumento padrão, alinhado a `scripts/setup/common/versions.env`.

### 15.3. Implantar

```bash
bash scripts/test/kubernetes.sh deploy
```

O script aplica `deploy/kubernetes/` com Kustomize e aguarda o rollout do Deployment `memorydb`.

Os manifests atuais definem:

- Deployment com uma réplica e estratégia `Recreate`;
- Service `ClusterIP` com portas TCP `6380` e health HTTP `8081`;
- `startupProbe` e `livenessProbe` em `GET /livez`;
- `readinessProbe` em `GET /readyz`;
- usuário não root UID/GID `65532`;
- filesystem raiz somente leitura, remoção de capabilities e `seccompProfile: RuntimeDefault`;
- `automountServiceAccountToken: false`;
- requests e limits de CPU/memória definidos no manifesto;
- `terminationGracePeriodSeconds: 20`.

A configuração da aplicação é fornecida pelo ConfigMap `memorydb-config`. Os valores atuais incluem `MEMORYDB_ADDR=:6380`, `MEMORYDB_HEALTH_ADDR=:8081`, perfil de recursos `mid`, timeout de leitura `30s`, timeout de escrita `10s` e timeout de shutdown `10s`.

O manifesto atual não configura `MEMORYDB_METRICS_ADDR` nem declara uma porta de métricas no Service. Portanto, o servidor utiliza o endereço padrão `127.0.0.1:9090`, quando habilitado. O endpoint permanece acessível somente pelo loopback do container, sem exposição pelo Service.

### 15.4. Validar a aplicação

Execute o smoke test:

```bash
bash scripts/test/kubernetes.sh smoke
```

Ele encaminha as portas do Service para o host, verifica `/livez` e `/readyz` e executa o cliente de demonstração Go. O cliente executa PING, SET, GET e DELETE pela porta TCP do Service.

Outras verificações:

```bash
bash scripts/test/kubernetes.sh readiness
bash scripts/test/kubernetes.sh liveness
```

`readiness` verifica a resposta de `/readyz` e a existência de endpoints prontos no EndpointSlice. `liveness` verifica a configuração da probe e a resposta saudável de `/livez`; não força uma falha artificial para provocar reinicialização do container.

### 15.5. Testar shutdown e autorrecuperação

Em um cluster de teste, execute:

```bash
bash scripts/test/kubernetes.sh shutdown
bash scripts/test/kubernetes.sh resilience
```

O teste de shutdown seleciona um Pod pronto e abre um port-forward diretamente para ele. Em seguida, verifica `/readyz` com HTTP 200, estabelece uma conexão TCP persistente utilizando o driver Go e solicita a exclusão do Pod.

Durante o encerramento, o teste observa `/readyz` retornar HTTP 503 e verifica a retirada do endpoint do Service por meio do EndpointSlice, com `ready=false`.

Enquanto a conexão TCP existente permanece aberta, o teste envia um PING e verifica a resposta PONG. Depois, fecha a conexão e aguarda o Deployment recuperar.

O teste também verifica os logs de shutdown do Pod.

O teste de resiliência exclui um Pod pronto e verifica se o Deployment cria outro Pod pronto e recupera `/readyz`.

Esses testes são disruptivos: provocam a substituição de Pods. Não os execute em um ambiente compartilhado ou de produção.

### 15.6. Pipeline completa

Para executar todas as verificações Kubernetes:

```bash
bash scripts/test/kubernetes.sh all
```

A pipeline completa constrói/carrega imagem, aplica manifests e executa os testes de ciclo de vida que excluem Pods. Use somente um cluster de teste.

### 15.7. Consultar recursos

```bash
kubectl --context kind-memorydb get deployment memorydb
kubectl --context kind-memorydb get pods -l app.kubernetes.io/name=memorydb -o wide
kubectl --context kind-memorydb get service memorydb
kubectl --context kind-memorydb get endpointslice \
    -l kubernetes.io/service-name=memorydb
kubectl --context kind-memorydb logs deployment/memorydb
```

A aplicação não possui persistência em disco. Os dados e registros de idempotência são perdidos quando o processo é reiniciado ou o Pod é substituído.

## 16. Referências técnicas

| Assunto | Arquivo |
|---|---|
| Arquitetura geral | `docs/tecnica/ARQUITETURA.md` |
| Componentes | `docs/tecnica/COMPONENTES.md` |
| Requisitos | `docs/requisitos/REQUISITOS.md` |
| Contrato Protobuf | `protocol/proto/memorydb/v1/memorydb.proto` |
| Configuração compartilhada | `shared/config/defaults.go` |
| Configuração do servidor | `server/internal/config/config.go` |
| Configuração do cliente de demonstração | `api/client/internal/config/config.go` |
| Engine | `server/internal/engine/engine.go` |
| Interface de Storage consumida pelo Engine | `server/internal/engine/storage.go` |
| Implementação do Storage | `storage/go/storage.go` |
| Tipo de entrada do Storage | `storage/go/entry.go` |
| Modelo interno | `server/internal/protocol/message.go` |
| Codec | `server/internal/codec/codec.go` |
| Codec Protobuf | `server/internal/codec/protobuf/codec.go` |
| Idempotência | `server/internal/idempotency/executor.go` |
| Fingerprint de operações | `server/internal/idempotency/fingerprint.go` |
| Handler TCP | `server/internal/transport/tcp/handler.go` |
| Servidor TCP | `server/internal/transport/tcp/server.go` |
| Logging | `server/internal/logging/` |
| Métricas Prometheus | `server/internal/metrics/` |
| Health | `server/internal/health/` |
| Framing | `transport/tcp/go/framing.go` |
| Conexão TCP | `transport/tcp/go/connection.go` |
| Driver Go | `drivers/go/client.go` |
| OperationID do driver | `drivers/go/operation_id.go` |
| Testes do driver Go | `drivers/go/client_test.go` |
| Testes do Storage | `storage/go/storage_test.go` |
| Cliente de demonstração | `api/client/main.go` |
| Executável do servidor | `server/cmd/memorydb/main.go` |
| Workspace Go | `go.work` |
| Guia específico do driver Go | `drivers/go/README.md` |
| Roadmap | `memorydb-roadmap.md` |
| Guia de testes | `docs/tecnica/TESTES.md` |
| Guia de recursos | `docs/tecnica/RECURSOS.md` |
| Scripts de validação | `scripts/test/local.sh`, `scripts/test/kubernetes.sh` e `scripts/test/` |

## 17. Referências externas

- Repositório: https://github.com/pescador95/memorydb
- Documentação oficial do Go: https://go.dev/doc/
- Download do Go: https://go.dev/dl/
- Gerenciamento de módulos Go: https://go.dev/doc/modules/managing-dependencies
- Pacote `context`: https://pkg.go.dev/context
- Pacote `errors`: https://pkg.go.dev/errors
- Pacote `crypto/rand`: https://pkg.go.dev/crypto/rand
- Protocol Buffers: https://protobuf.dev/
- Prometheus: https://prometheus.io/docs/introduction/overview/

---

**MemoryDB**

Servidor chave-valor em memória com comunicação TCP e protocolo Protocol Buffers.
