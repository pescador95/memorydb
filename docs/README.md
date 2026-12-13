# Documentação Técnica e Guia de Utilização do MemoryDB

Esta pasta reúne a documentação técnica, os requisitos e o manual de utilização do MemoryDB.

MemoryDB é um servidor chave-valor em memória, implementado em Go, com comunicação TCP e mensagens Protocol Buffers (Protobuf).

O projeto separa armazenamento, execução de comandos, protocolo interno, serialização, transporte, controle de idempotência, observabilidade e drivers. Essa organização permite evoluir os componentes sem acoplar diretamente o núcleo do banco às tecnologias de comunicação e monitoramento.

## 1. Estado atual

A implementação atual contempla:

- Servidor TCP com conexões persistentes.
- Comandos PING, SET, GET e DELETE.
- Armazenamento de chaves `string` e valores `[]byte`.
- Compartilhamento dos dados entre conexões da mesma instância.
- Proteção concorrente do armazenamento.
- Storage implementado como módulo Go independente, reutilizado pelo servidor como biblioteca no mesmo processo.
- Injeção da implementação concreta de Storage no Engine por meio de uma interface definida pelo próprio Engine.
- Framing TCP independente da serialização.
- Contrato externo definido em Protobuf.
- Driver cliente Go.
- Operações do driver com suporte a `context.Context`.
- Tratamento de erros de comunicação e resultados indeterminados.
- Atendimento concorrente de múltiplos clientes.
- Limite configurável de conexões TCP simultâneas.
- Timeouts configuráveis de leitura e escrita no transporte TCP.
- Encerramento gracioso do servidor, com fechamento forçado de conexões quando o prazo de shutdown expira.
- Servidor HTTP de health separado do listener TCP, com `GET /livez` e `GET /readyz`.
- Endpoint HTTP independente para exposição de métricas Prometheus.
- Registro de métricas de solicitações, conexões, processamento, Storage e idempotência.
- Interfaces de observação que mantêm Handler e servidor TCP desacoplados da implementação de métricas.
- Coletor periódico de métricas de Storage e idempotência.
- Registro Prometheus privado por instância do servidor.
- Logging operacional estruturado em JSON, com `log/slog`, níveis configuráveis e saída em stdout.
- Registro de eventos de inicialização, configuração de recursos, falhas de execução e encerramento.
- Classificação e registro de falhas de processamento de conexões TCP por severidade.
- Manifests Kubernetes com Deployment, Service e ConfigMap, incluindo startup, liveness e readiness probes.
- Execução local em Kind com imagem container mínima, usuário não root e filesystem raiz somente leitura.
- Workspace Go composto por sete módulos independentes.
- Idempotência server-side para operações SET e DELETE.
- Identificação de operações por `OperationID` de 16 bytes.
- Deduplicação de solicitações repetidas e reprodução de respostas.
- Detecção de reutilização de `OperationID` com parâmetros diferentes.
- Controle de retenção e capacidade dos registros de idempotência.
- Dimensionamento de recursos por perfis `low`, `mid`, `high`, `auto` e `custom`.
- Detecção de CPU e memória disponíveis no Linux (incluindo limites de cgroups v1/v2) e no Windows (recursos do host).
- Limites lógicos configuráveis para Storage, idempotência, processamento, conexões, requisições em processamento e tamanho de frame.

### Limitações importantes

A implementação atual não possui:

- Persistência em disco.
- Expiração funcional por TTL.
- Autenticação ou autorização.
- TLS.
- Isolamento de dados por tenant.
- Multiplexação de solicitações na mesma conexão.
- Pool de conexões integrado ao driver Go.
- Reconexão ou retry automático.
- Persistência dos registros de idempotência.
- Replicação ou compartilhamento de registros de idempotência entre instâncias.
- Garantia de execução exatamente uma vez.
- Tracing distribuído.
- Exportação de métricas por OTLP.
- Centralização integrada de logs e métricas.
- Dashboards Grafana ou integração pronta com Loki e Tempo.
- Métricas agregadas do contêiner ou host.
- Limite rígido de memória do processo aplicado pelo runtime ou pelo sistema operacional.

O campo `ttl_ms` existe no contrato Protobuf, mas valores positivos são rejeitados como funcionalidade não suportada.

A idempotência está implementada somente para SET e DELETE. PING e GET não utilizam `OperationID`.

Os registros de idempotência são mantidos em memória, na instância do servidor. A retenção padrão dos registros concluídos é de 24 horas, com capacidade padrão de 100.000 registros. Operações em andamento também ocupam capacidade e não expiram enquanto estiverem em execução.

A recuperação de uma resposta indeterminada depende de uma nova tentativa com o mesmo `OperationID` e os mesmos parâmetros, enquanto o registro correspondente ainda estiver retido na mesma instância. Reinicializações ou encerramentos do processo eliminam os registros.

O `request_id` permite correlacionar solicitações e respostas, mas não substitui o `OperationID`. O primeiro identifica uma tentativa de comunicação; o segundo identifica uma operação lógica de mutação.

O limite de conexões controla quantas conexões TCP simultâneas o servidor admite. Ele não limita diretamente a quantidade de operações por conexão e não representa suporte a multiplexação.

Os timeouts de leitura e escrita são aplicados às respectivas operações de I/O TCP. Eles não representam um prazo global de execução de uma operação de negócio.

### Logging e métricas

O servidor produz logs operacionais estruturados em JSON por stdout, utilizando `log/slog`. O nível mínimo é configurado por `MEMORYDB_LOG_LEVEL`, com suporte a `DEBUG`, `INFO`, `WARN` e `ERROR`.

As métricas são expostas separadamente por um servidor HTTP independente, utilizando Prometheus e um registry privado por instância. O endpoint padrão é `http://127.0.0.1:9090/metrics`.

A configuração é feita por `MEMORYDB_METRICS_ADDR`:

- Padrão: `127.0.0.1:9090`.
- Endereço diferente: altera o endereço de escuta do endpoint.
- Valor vazio: desabilita o endpoint de métricas.

A implementação registra 12 métricas:

| Métrica | Informação observada |
|---|---|
| `memorydb_requests_received_total` | Solicitações recebidas |
| `memorydb_requests_completed_total` | Solicitações concluídas |
| `memorydb_request_duration_seconds` | Duração do processamento das solicitações |
| `memorydb_active_connections` | Conexões TCP ativas |
| `memorydb_rejected_connections_total` | Conexões rejeitadas |
| `memorydb_in_flight_requests` | Requisições em processamento |
| `memorydb_processing_memory_reserved_bytes` | Memória lógica reservada para processamento |
| `memorydb_protocol_errors_total` | Erros de protocolo |
| `memorydb_storage_entries` | Entradas existentes no Storage |
| `memorydb_storage_memory_used_bytes` | Memória lógica contabilizada pelo Storage |
| `memorydb_idempotency_entries` | Registros existentes no executor de idempotência |
| `memorydb_idempotency_memory_used_bytes` | Memória lógica contabilizada pela idempotência |

As métricas de solicitações utilizam rótulos de baixa cardinalidade para operação e resultado. Chaves, valores, `RequestID`, `OperationID` e identificadores de clientes não são utilizados como rótulos.

O coletor atualiza as métricas de Storage e idempotência imediatamente na inicialização e, depois, em intervalos de cinco segundos.

As métricas `memorydb_*` contabilizam recursos lógicos; as métricas `go_*` descrevem o runtime Go, incluindo heap, goroutines e GC. As métricas `process_*` são do processo do servidor: `process_cpu_seconds_total` acumula segundos de CPU e `process_resident_memory_bytes` mede RSS (working set no Windows). Elas não representam o consumo agregado do contêiner ou host. O MemoryDB não aplica um limite do runtime por `GOMEMLIMIT` ou `debug.SetMemoryLimit`.

O endpoint de métricas não possui TLS ou autenticação integrados. Deve ser protegido pela configuração de rede e infraestrutura do ambiente.

Além de logs e métricas, o servidor pode exportar spans locais de requisições TCP em JSON no stdout com `MEMORYDB_TRACE_STDOUT=true`. Configure `MEMORYDB_TRACE_OTLP_ENDPOINT` para enviar spans a um receptor OTLP/HTTP. Não há propagação de contexto entre cliente e servidor, centralização integrada ou dashboards prontos.

### Dimensionamento de recursos

A configuração de recursos é carregada no startup pelo pacote público `server/resources`. O perfil padrão é `mid`. Os perfis `low`, `mid` e `high` usam presets fixos; `auto` dimensiona com base nos recursos detectados; `custom` recebe CPU e orçamento de memória explicitamente.

A detecção Linux considera o host e os limites aplicáveis de cgroups v1/v2. No Windows, considera os recursos do host e ainda não consulta Windows Job Objects. Consulte o [guia de dimensionamento de recursos](./tecnica/RECURSOS.md) para os valores dos perfis, variáveis de ambiente, algoritmo, API Go e limitações.

## 2. Documentação disponível

| Documento | Conteúdo | Público principal |
|---|---|---|
| [Arquitetura técnica](./tecnica/ARQUITETURA.md) | Camadas, módulos, fluxos, contratos, dependências e decisões arquiteturais observáveis | Desenvolvedores e arquitetos |
| [Catálogo de componentes](./tecnica/COMPONENTES.md) | Responsabilidades, interfaces, arquivos, dependências e comportamentos dos componentes | Desenvolvedores e mantenedores |
| [Requisitos e critérios de aceite](./requisitos/REQUISITOS.md) | Requisitos funcionais e não funcionais, cenários, casos de borda, lacunas e rastreabilidade | Desenvolvimento e QA |
| [Manual do usuário](./usuario/MANUAL.md) | Pré-requisitos, inicialização, demonstração, comandos, driver Go, erros e limitações | Desenvolvedores consumidores, QA e suporte |
| [Guia do driver Go](../drivers/go/README.md) | Instalação e integração do driver Go em aplicações independentes | Desenvolvedores consumidores |
| [Guia de testes](./tecnica/TESTES.md) | Pipelines locais Go e integração Kubernetes/Kind, health checks, shutdown, resiliência e cobertura | Desenvolvimento e QA |
| [Dimensionamento de recursos](./tecnica/RECURSOS.md) | Perfis, detecção de recursos, orçamentos, variáveis de ambiente e limitações | Desenvolvimento e operação |

## 3. Ferramentas de desenvolvimento e integração

Os scripts de setup, geração Protobuf, build e testes estão documentados em [`scripts/README.md`](../scripts/README.md). O guia descreve os pontos de entrada `scripts/test/local.sh` e `scripts/test/kubernetes.sh`, incluindo os testes de integração executados no Kind.

## 4. Por onde começar

### Quero executar o MemoryDB

Consulte o [Manual do usuário](./usuario/MANUAL.md).

O documento apresenta os pré-requisitos, a inicialização do servidor, a configuração do endereço TCP e a execução do cliente de demonstração.

### Quero executar os testes e validar o projeto

Consulte o [Guia de testes](./tecnica/TESTES.md).

### Quero integrar uma aplicação Go

Consulte o [Manual do usuário](./usuario/MANUAL.md) e o [Guia do driver Go](../drivers/go/README.md).

Eles apresentam a conexão, os comandos disponíveis, as operações com contexto, o tratamento de erros, a utilização de `OperationID` e as limitações do driver.

### Quero entender a arquitetura

Comece por [Arquitetura técnica](./tecnica/ARQUITETURA.md).

Em seguida, consulte o [Catálogo de componentes](./tecnica/COMPONENTES.md) para localizar responsabilidades e arquivos específicos.

### Quero verificar o que está implementado

Consulte [Requisitos e critérios de aceite](./requisitos/REQUISITOS.md).

O documento diferencia comportamentos implementados, critérios de aceite, limitações e funcionalidades pendentes.

### Quero conhecer as próximas evoluções

Consulte o [Roadmap de implementação](../memorydb-roadmap.md).

O roadmap apresenta objetivos, princípios, etapas e evoluções planejadas. Itens descritos como planejados não devem ser interpretados como funcionalidades disponíveis.

## 5. Estrutura modular do projeto

O MemoryDB utiliza um workspace Go definido em `go.work`, composto por sete módulos independentes.

| Módulo | Caminho | Responsabilidade |
|---|---|---|
| Servidor | `server/` | Executável, Engine, interfaces internas, codec, handler TCP, métricas e integração com idempotência |
| Storage | `storage/go/` | Biblioteca independente de armazenamento em memória, com operações concorrentes de leitura, escrita e remoção |
| Transporte TCP | `transport/tcp/go/` | Conexão TCP e framing, independentes da serialização |
| Protocolo gerado | `protocol/generated/go/` | Tipos Go gerados a partir do schema Protobuf |
| Driver Go | `drivers/go/` | Biblioteca cliente para comunicação com o servidor |
| API de demonstração | `api/` | Aplicação executável que utiliza o driver Go |
| Shared | `shared/` | Configurações e definições compartilhadas entre módulos |

O contrato Protobuf está definido em:

`protocol/proto/memorydb/v1/memorydb.proto`

Cada módulo possui seu próprio `go.mod`. O workspace permite desenvolver e testar os módulos locais de forma integrada, sem exigir que estejam publicados como dependências externas.

O módulo Storage possui identidade e ciclo de dependências próprios, mas sua utilização pelo servidor ocorre como biblioteca Go. A implementação concreta é criada na inicialização do servidor e injetada no Engine por meio de uma interface definida no módulo Server.

Portanto, Engine e Storage executam no mesmo processo, compartilham o espaço de endereçamento e o heap da aplicação e se comunicam por chamadas locais de métodos. Não existe comunicação RPC, IPC ou tráfego de rede entre esses componentes.

O workspace facilita o desenvolvimento conjunto, mas aplicações independentes devem utilizar versões publicadas ou referências locais configuradas para os módulos dos quais dependem.

## 6. Fluxo geral de comunicação

O fluxo de uma operação segue esta sequência:

```mermaid
flowchart LR
    Client["Aplicação cliente"]
    Driver["Driver Go"]
    TCP["Transporte TCP"]
    Codec["Codec Protobuf"]
    Handler["Handler TCP"]
    Executor["Executor de idempotência"]
    Engine["Engine"]
    Storage["Storage (módulo independente)"]

    Client --> Driver
    Driver --> TCP
    TCP --> Codec
    Codec --> Handler
    Handler --> Executor
    Executor --> Engine
    Engine --> Storage

    Storage --> Engine
    Engine --> Executor
    Executor --> Handler
    Handler --> Codec
    Codec --> TCP
    TCP --> Driver
    Driver --> Client
```

O transporte delimita as mensagens em frames TCP. O codec converte entre o modelo interno e o contrato Protobuf. O handler interpreta as solicitações e encaminha as operações ao executor de idempotência.

Para SET e DELETE, o executor verifica o `OperationID`, compara a impressão digital da operação e controla a execução ou a reprodução de resultados. Quando necessário, encaminha a operação ao Engine, que executa o comando sobre o Storage por meio da interface de armazenamento.

PING e GET são encaminhados diretamente ao Engine, sem utilização do mecanismo de idempotência.

O Engine depende da abstração de Storage, não da implementação concreta. Na inicialização, o executável do servidor instancia o módulo `storage/go` e injeta essa implementação no Engine.

Essa separação modular não introduz uma fronteira de processo: a interação entre Engine e Storage permanece local, por chamadas de métodos Go.

A resposta percorre o caminho inverso até o cliente.

### Observabilidade

A implementação de métricas fica no módulo `server`, em `server/internal/metrics`.

O Handler e o servidor TCP recebem implementações de interfaces de observação, sem depender diretamente do pacote Prometheus. O executável compõe as dependências e fornece a mesma instância de métricas aos observadores correspondentes.

O coletor consulta Storage e o executor de idempotência para atualizar as métricas de entradas e memória lógica contabilizada. Essa coleta ocorre na inicialização e periodicamente.

O endpoint HTTP de métricas é independente dos listeners TCP e de health. A exposição Prometheus não participa do caminho de execução de comandos entre cliente, Handler, Engine e Storage.

## 7. Idempotência

O MemoryDB implementa idempotência server-side para SET e DELETE.

Cada operação lógica de mutação deve possuir um `OperationID` de 16 bytes, fornecido pelo cliente. O driver Go disponibiliza a função `NewOperationID()` para gerar identificadores.

O comportamento implementado contempla:

- Reutilização do mesmo identificador com os mesmos parâmetros: reprodução do resultado original.
- Reutilização do mesmo identificador com parâmetros diferentes: rejeição por conflito.
- Solicitações concorrentes com o mesmo identificador e parâmetros: aguardam a operação original e recebem resultado equivalente.
- Atualização do `request_id` da resposta reproduzida para corresponder à tentativa atual.
- Retenção de registros concluídos por 24 horas.
- Capacidade padrão de 100.000 registros por instância.
- Contabilização de operações em andamento na capacidade disponível.
- Rejeição de novos identificadores quando a capacidade está esgotada, sem reservar o identificador rejeitado.

A impressão digital da operação é calculada com SHA-256 e considera o tipo de operação, a chave e os parâmetros relevantes. Para SET, também considera o valor e o TTL. O próprio `OperationID` não integra a impressão digital.

O mecanismo não remove antecipadamente registros válidos para liberar espaço. Quando a capacidade é atingida, novas operações são rejeitadas até que haja capacidade disponível.

A idempotência não oferece garantia de execução exatamente uma vez. Os registros são voláteis, não são replicados e não sobrevivem à reinicialização do servidor.

Para detalhes sobre o contrato, os estados, os erros e o comportamento em situações de falha, consulte a [Arquitetura técnica](./tecnica/ARQUITETURA.md) e o [Manual do usuário](./usuario/MANUAL.md).

## 8. Validação técnica

Em 09/12/2026, a pipeline local completa foi executada a partir da raiz do repositório:

```bash
bash scripts/test/local.sh all
```

Todas as sete etapas foram concluídas com sucesso:

| Etapa | Resultado |
|---|---|
| `format` | Aprovada |
| `vet` | Aprovada |
| `unit` | Aprovada |
| `race` | Aprovada |
| `build` | Aprovada |
| `coverage` | Aprovada |
| `uncovered` | Aprovada |

A execução percorreu os sete módulos Go do workspace.

### 8.1. Cobertura registrada

| Módulo | Cobertura agregada |
|---|---:|
| `api` | 96,6% |
| `drivers/go` | 66,1% |
| `protocol/generated/go` | 0,0% |
| `server` | 91,2% |
| `shared` | 100,0% |
| `transport/tcp/go` | 97,8% |
| `storage/go` | 96,9% |

Os percentuais representam a cobertura agregada dos módulos na execução indicada.

Há duas particularidades importantes:

- No módulo `drivers/go`, o pacote da biblioteca cliente apresentou 94,3% de cobertura. O agregado do módulo é 66,1% porque inclui os executáveis auxiliares `cmd/k8s-shutdown-client` e `cmd/observability-smoke`, que não possuem testes próprios.
- No módulo `protocol/generated/go`, o percentual de 0,0% corresponde aos tipos Protobuf gerados, sem testes próprios. Isso não significa ausência de testes dos fluxos que utilizam o protocolo.

No módulo `server`, não há arquivos inteiros sem cobertura, embora existam blocos parcialmente não executados. Os relatórios detalhados por arquivo e os blocos não cobertos são gerados em `coverage/`.

Esses percentuais são evidências da execução informada em 09/12/2026, não garantias para alterações futuras.

### 8.2. Escopo dos testes

O projeto possui testes automatizados para os principais componentes e fluxos:

- Engine e validação de comandos.
- Storage e concorrência.
- Codificação e decodificação Protobuf.
- Framing TCP, fragmentação, limites e escritas parciais.
- Atendimento de múltiplas conexões.
- Compartilhamento de armazenamento entre clientes.
- Executor de idempotência.
- Deduplicação, conflitos e operações concorrentes com o mesmo identificador.
- Retenção e capacidade dos registros de idempotência.
- Operações e concorrência no driver Go.
- Cancelamento, deadlines e falhas de comunicação.
- Resultados indeterminados.
- Limites de conexões simultâneas.
- Timeouts de leitura e escrita.
- Dimensionamento por perfis e detecção de recursos no Linux/Windows.
- Testes de parsing de configuração, cgroups, limites herdados, valores ilimitados e validação de orçamentos.
- Encerramento gracioso e forçado do servidor.
- Criação do logger, níveis e saída estruturada.
- Registro e classificação de falhas do servidor TCP.
- Métricas de solicitações, conexões, processamento, Storage e idempotência.
- Coleta e atualização das métricas.

Os procedimentos reproduzíveis de validação estão centralizados nos scripts de `scripts/test/` e documentados no [Guia de testes](./tecnica/TESTES.md).

### 8.3. Integração Kubernetes

A validação Kubernetes utiliza um cluster local Kind e contempla verificações de pré-requisitos, cluster, imagem, deploy, smoke tests, readiness, liveness, shutdown e resiliência.

Esses testes complementam a validação dos módulos Go, verificando o comportamento integrado da aplicação no ambiente Kubernetes. A pipeline completa altera o cluster e exclui Pods durante as etapas de shutdown e resiliência; deve ser executada somente em ambiente de teste.

Consulte o [Guia de testes](./tecnica/TESTES.md) para os comandos, critérios e limitações de cada etapa.

## 9. Documentação e manutenção

A documentação deve acompanhar o comportamento efetivamente implementado.

Ao alterar o projeto:

1. Atualize a arquitetura quando houver mudança de camadas, dependências, fluxos ou contratos.
2. Atualize o catálogo de componentes quando responsabilidades, interfaces ou arquivos forem alterados.
3. Atualize os requisitos quando houver mudança de comportamento ou de critérios de aceite.
4. Atualize o manual quando houver mudança de instalação, configuração, utilização ou tratamento de erros.
5. Atualize o roadmap quando prioridades, etapas ou objetivos planejados forem modificados.
6. Atualize o guia de testes quando scripts, etapas, critérios ou resultados documentados forem alterados.
7. Registre evidências de testes com os comandos efetivamente executados e seus resultados.

Distinga sempre:

- **Implementado:** comportamento presente no código e verificável.
- **Validado:** comportamento coberto por uma execução de teste ou verificação identificável.
- **Planejado:** evolução prevista, ainda não implementada.
- **Lacuna:** capacidade ausente ou comportamento ainda não definido.

Não apresente uma funcionalidade planejada como disponível nem uma execução antiga como evidência de validação do estado atual do código.

## 10. Referências do projeto

- [Repositório MemoryDB](https://github.com/pescador95/memorydb)
- [Documentação oficial do Go](https://go.dev/doc/)
- [Gerenciamento de módulos Go](https://go.dev/doc/modules/managing-dependencies)
- [Protocol Buffers](https://protobuf.dev/)

---

**MemoryDB**

Servidor chave-valor em memória com comunicação TCP e protocolo Protocol Buffers.
