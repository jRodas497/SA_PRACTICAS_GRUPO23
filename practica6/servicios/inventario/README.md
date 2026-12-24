# Inventario (práctica 6)

Servicio gRPC de Inventario de la fase 2 del proyecto (tag `v2.0.0`), copiado sin cambiar su lógica y con la instrumentación de la práctica 6: métricas RED con los nombres del [contrato de integración](../../docs/contrato-integracion.md), logs JSON con `trace_id` y `span_id`, trazas con el SDK de OpenTelemetry y fallas controladas por configuración. Lo usa Órdenes para reservar el asiento de una compra con `ReservarAsiento`.

## Qué hay en esta carpeta

| Ruta | Contenido |
|---|---|
| `servicio/` | El servicio: dominio, casos de uso, adaptadores gRPC y PostgreSQL, y la plataforma (seguridad, límites, observabilidad, fallas) |
| `comun-eventos/` | Publicador de la Outbox y correlación, igual que en la fase 2 |
| `proto/` | Contratos gRPC que compila el servicio |
| `avro/` | Esquemas de los eventos que carga el publicador de la Outbox |
| `fixtures/contratos/` | Ejemplos de petición y respuesta de cada método, que verifican las pruebas |
| `fixtures/asientos.csv` | Los 1 216 asientos que crea `sembrar` (`evento_id,asiento_id`), para el generador de tráfico |
| `Dockerfile` | Imagen del servicio; el contexto de construcción es `practica6/`, como en los otros servicios |
| `prueba-local.sh` | Levanta Inventario con PostgreSQL y Jaeger en Docker, sin Kubernetes |

## Qué cambió respecto de la fase 2

| Tema | Fase 2 | Práctica 6 |
|---|---|---|
| Métricas RED | `grpc_server_handled_total{grpc_service,grpc_method,grpc_code}` y `grpc_server_handling_seconds`, con códigos al estilo de Go (`FailedPrecondition`) | `ticketera_requests_total{service,method,code}` y `ticketera_request_duration_seconds{service,method,code}`, con el código de gRPC en mayúsculas (`FAILED_PRECONDITION`) y sin contar las sondas de salud |
| Métrica de negocio | `ticketera_asientos_vendidos_total` y asientos por evento | Las mismas, más `ticketera_reservations_total{result}` |
| Trazas | Solo `x-correlation-id` | SDK de OpenTelemetry: span de servidor por llamada gRPC con el contexto W3C de la metadata y span manual `inventario.reservar_asiento` |
| Logs | JSON (formato logstash) | Los mismos, con `service`, `trace_id` y `span_id` |
| Fallas | No había | `FALLA_LATENCIA` y `FALLA_TASA_ERRORES` en `ReservarAsiento`, cada una con un log `WARN` |
| Seguridad | Siempre exige un JWT de Keycloak | Igual por defecto; `TICKETERA_SEGURIDAD_HABILITADA=false` toma el comprador de `x-comprador-id` |
| Outbox | Publica en Kafka con Schema Registry | Igual por defecto; `TICKETERA_EVENTOS_HABILITADO=false` deja los eventos en la tabla |

## Señales

| Señal | Qué sale | Dónde |
|---|---|---|
| Métricas | `ticketera_requests_total`, `ticketera_request_duration_seconds`, `ticketera_reservations_total`, `ticketera_asientos_*`, JVM y pool | `:8081/actuator/prometheus` |
| Logs | Una línea JSON por evento con `level`, `service`, `message`, `trace_id`, `span_id` y los campos de cada evento | stdout |
| Trazas | Span `SERVER` por llamada gRPC (`ticketera.v1.InventarioService/ReservarAsiento`) e hijo `inventario.reservar_asiento` con `ticketera.evento_id`, `ticketera.asiento_id`, `ticketera.request_id`, `ticketera.reserva_id` y `ticketera.resultado` | OTLP hacia el Collector |

Todas las métricas llevan `service="inventario"` (sale de `OTEL_SERVICE_NAME`); el ServiceMonitor la conserva con `honorLabels: true`. Según el contrato, todo código distinto de `OK` cuenta como error en la tasa de errores; `ticketera_reservations_total` separa los rechazos de negocio de las fallas.

Resultados de `ticketera_reservations_total`: `created` (reserva concedida, también el reintento con el mismo `request_id`), `unavailable` (asiento ocupado), `rejected` (asiento inexistente o `request_id` usado para otro asiento) y `error` (falla del servicio o falla controlada).

## Variables de la práctica 6

Además de las de la fase 2 (base de datos, puertos, límites; ver `servicio/src/main/resources/application.yml`):

| Variable | Por defecto | Uso |
|---|---|---|
| `OTEL_SERVICE_NAME` | `inventario` | Nombre en Jaeger y campo `service` de los logs |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | sin valor: no exporta | Collector: `http://otel-collector.observability:4317` |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `grpc` | |
| `OTEL_TRACES_SAMPLER`, `OTEL_TRACES_SAMPLER_ARG` | `parentbased_traceidratio`, `1.0` | Muestreo |
| `FALLA_LATENCIA` | `0s` | Espera antes de cada `ReservarAsiento` (`500ms`, `2s`) |
| `FALLA_TASA_ERRORES` | `0` | De 0 a 1: fracción de reservas que fallan con `INTERNAL` y razón `FALLA_CONTROLADA` |
| `TICKETERA_SEGURIDAD_HABILITADA` | `true` | `false` en el clúster local, sin Keycloak |
| `TICKETERA_EVENTOS_HABILITADO` | `true` | `false` en la práctica 6: el flujo no consume `ReservaCreada` |

Sin `OTEL_EXPORTER_OTLP_ENDPOINT` el servicio avisa al arrancar y no exporta. Con un endpoint equivocado sigue atendiendo, y cada lote perdido deja un log `error` de `GrpcExporter` (`Failed to export N spans`).

## Compilar y probar

Requiere JDK 21 o posterior y Docker (las pruebas de persistencia usan Testcontainers):

```bash
cd practica6/servicios/inventario
./mvnw -B test
cd ../..
scripts/construir-imagenes.sh inventario    # o: docker build -f servicios/inventario/Dockerfile -t ticketera/inventario:p6 .
```

En el clúster lo despliega `scripts/desplegar-servicios.sh` con [`infra/apps/inventario.yaml`](../../infra/apps/inventario.yaml), que apaga la seguridad y la Outbox y deja las fallas en cero. Las fallas se cambian con `scripts/fallas.sh`.

## Prueba local sin Kubernetes

`prueba-local.sh` crea la red `p6-local` con PostgreSQL, Jaeger 2.20.0 e Inventario (unos 1,3 GB de RAM), migra y siembra la base, y deja gRPC en `127.0.0.1:29090`, las métricas en `127.0.0.1:28081` y la interfaz de Jaeger en `http://127.0.0.1:26686`. Requiere `grpcurl` y `jq`.

```bash
cd practica6/servicios/inventario
./prueba-local.sh

IFS=, read -r EVENTO ASIENTO < <(sed -n 2p fixtures/asientos.csv)
TRACEPARENT=00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01

# Reserva con un contexto W3C, como la haría Órdenes
grpcurl -plaintext -import-path proto -proto inventario.proto \
  -H "traceparent: $TRACEPARENT" -H "x-comprador-id: ana" \
  -d "{\"evento_id\":\"$EVENTO\",\"asiento_id\":\"$ASIENTO\",\"request_id\":\"demo-1\"}" \
  127.0.0.1:29090 ticketera.v1.InventarioService/ReservarAsiento

# Otro comprador pide el mismo asiento: FAILED_PRECONDITION, resultado de negocio
grpcurl -plaintext -import-path proto -proto inventario.proto -H "x-comprador-id: beto" \
  -d "{\"evento_id\":\"$EVENTO\",\"asiento_id\":\"$ASIENTO\",\"request_id\":\"demo-2\"}" \
  127.0.0.1:29090 ticketera.v1.InventarioService/ReservarAsiento

curl -s 127.0.0.1:28081/actuator/prometheus | grep -E '^ticketera_(requests_total|reservations_total)'
docker logs p6-local-inventario 2>&1 | grep 4bf92f3577b34da6a3ce929d0e0e4736 | jq -c '{level,service,message,trace_id,span_id}'
sleep 6   # el SDK manda los spans a Jaeger en lotes cada 5 s
curl -s 127.0.0.1:26686/api/traces/4bf92f3577b34da6a3ce929d0e0e4736 \
  | jq -r '.data[0].spans[] | "\(.operationName) \(.spanID) padre=\(.references[0].spanID)"'

./prueba-local.sh limpiar
```

Resultado esperado:

- La primera reserva queda en `ESTADO_RESERVA_ACTIVA`; la segunda responde `FailedPrecondition` (`grpcurl` escribe el código al estilo de Go).
- Métricas: `ticketera_requests_total` con `service="inventario"`, `code="OK"` y `code="FAILED_PRECONDITION"` para `method="ReservarAsiento"`, y `ticketera_reservations_total` con `created` 1 y `unavailable` 1.
- El log `Llamada gRPC terminada` lleva `service` `inventario`, el `trace_id` del `traceparent` y el `span_id` del span de servidor.
- En Jaeger, el span `ticketera.v1.InventarioService/ReservarAsiento` es hijo de `00f067aa0ba902b7` (el padre que mandó el cliente) y tiene como hijo a `inventario.reservar_asiento`.

Para ver las fallas, se arranca de nuevo con la variable y se repite la reserva con otro asiento:

```bash
FALLA_LATENCIA=1500ms ./prueba-local.sh   # la reserva tarda ~1,5 s; log WARN y evento falla.latencia en el span
FALLA_TASA_ERRORES=1 ./prueba-local.sh    # INTERNAL con razón FALLA_CONTROLADA; log WARN, span en error, result="error"
```
