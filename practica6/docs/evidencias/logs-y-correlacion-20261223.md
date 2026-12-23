# Logs, cardinalidad y correlación, 23 de diciembre de 2026

Salidas de la terminal y capturas de Grafana en el clúster local `ticketera-p6`, el mismo del [ensayo del diagnóstico guiado](diagnostico-guiado-20261223.md), todavía con el kube-prometheus-stack provisional. Horas de Guatemala (UTC−6). No corría el generador de tráfico: se hicieron compras sueltas con un `trace_id` conocido y se consultaron Loki, Prometheus y Jaeger por su API. Explicación de cada resultado: [Inventario, logs y Grafana](../logs-y-grafana.md).

| Prueba | Resultado |
|---|---|
| Logs de una reserva en Inventario, por su `trace_id` | Las 2 líneas de esa traza |
| Logs de una compra sintética en Pagos, por su `trace_id` | Las 3 líneas de esa traza |
| Traza → logs y log → traza en Grafana, con Pagos | Funcionan; con Inventario ya se habían probado en el ensayo del diagnóstico |
| Etiquetas de Loki en 24 h | Solo `app`, `level` y `namespace`: 28 streams en total, 9 en `ticketera` |
| `trace_id` distintos en los logs de `ticketera` en una hora | 389, ninguno como etiqueta |
| Series `ticketera_*` en Prometheus | 145 de 50 814 |
| Endpoint OTLP equivocado en Inventario | La traza no llega a Jaeger; Loki muestra `Failed to export 2 spans` y el log de la reserva con su `trace_id`. Restaurado, la traza siguiente llega |

## 1. Dos compras con un trace_id conocido

Reserva en Inventario con un `traceparent` propio, como la haría Órdenes, y la misma reserva con otro `request_id` para que el asiento esté ocupado (con `kubectl -n ticketera port-forward svc/inventario 9090` abierto):

```bash
grpcurl -plaintext -import-path servicios/inventario/proto -proto inventario.proto \
  -H "traceparent: 00-<trace_id>-<span_id>-01" -H 'x-comprador-id: evidencia-t12' \
  -d '{"evento_id":"<evento>","asiento_id":"<asiento>","request_id":"t12-<trace_id>"}' \
  127.0.0.1:9090 ticketera.v1.InventarioService/ReservarAsiento
```

```
16:56:16 traceparent: 00-fce771bd11a789fef205f0ba2216d57d-8f33a5caa84eb046-01
{"estado":"ESTADO_RESERVA_ACTIVA","expiresAt":"2026-12-23T23:06:16.518300656Z"}
Mismo asiento con otro request_id:
ERROR:   Code: FailedPrecondition   Message: el asiento 18d584c4-… del evento 96c49eac-… no está disponible
```

Compra sintética hacia Pagos con el emisor del integrante 3 (`kubectl -n ticketera exec deploy/pagos -c pagos -- /app/emisor -n 1`):

```
16:56:16 trace_id de la compra: 0f677b9309da589b1c7d0b05b262efc8
```

## 2. Los logs de cada traza

Consultas a `/loki/api/v1/query_range` a las 16:56:31, 15 s después de las compras:

```
LogQL: {namespace="ticketera"} | json | trace_id="fce771bd11a789fef205f0ba2216d57d"
inventario  INFO  Llamada gRPC terminada            <- resultado OK
inventario  INFO  Llamada gRPC terminada            <- resultado FAILED_PRECONDITION

LogQL: {namespace="ticketera"} | json | trace_id="0f677b9309da589b1c7d0b05b262efc8"
pagos  INFO  cobro simulado registrado
pagos  INFO  PagoProcesado publicado y confirmado por Kafka
pagos  INFO  clave reservada en Redis con SET NX EX 86400
```

La línea completa de la segunda reserva: el `trace_id`, el `span_id` y los datos de la llamada van dentro del JSON, no como etiquetas.

```json
{"@timestamp":"2026-12-23T22:56:16.537607679Z","message":"Llamada gRPC terminada",
 "logger_name":"ticketera.plataforma.observabilidad.InterceptorDeCorrelacion","level":"INFO",
 "correlationId":"18b769e9-2be3-4867-8e96-c07fda63a1bd","operacion":"ticketera.v1.InventarioService/ReservarAsiento",
 "resultado":"FAILED_PRECONDITION","duracionMs":1,"service":"inventario",
 "trace_id":"fce771bd11a789fef205f0ba2216d57d","span_id":"b8219bc0007faa95"}
```

## 3. Correlación en Grafana, con Pagos

Traza → logs. En Explore, la traza `0f677b93…` (emisor y Pagos, 5 spans); en el span `cobrar orden`, el botón **Related logs** abre a la derecha `{namespace="ticketera"} |= "0f677b9309da589b1c7d0b05b262efc8"` con las 3 líneas de Pagos:

![Traza de Pagos y sus logs](logs-y-correlacion-20261223/1-traza-pagos-a-logs.png)

Log → traza. El log del cobro, abierto: Loki solo indexa `app`, `level` y `namespace` (*Indexed labels*); `ordenId`, `idempotencyKey`, `pagoId` y `trace_id` son campos de la línea. El campo derivado muestra **Ver traza en Jaeger**:

![Log de Pagos con el enlace a su traza](logs-y-correlacion-20261223/2-log-pagos-a-traza.png)

Lo mismo con Inventario, durante la falla de latencia: capturas 5 y 6 del [ensayo del diagnóstico guiado](diagnostico-guiado-20261223.md#los-logs-de-esa-traza-explican-la-causa).

## 4. Etiquetas y streams de Loki

`/loki/api/v1/labels`, `/loki/api/v1/label/<etiqueta>/values` y `/loki/api/v1/series`, últimas 24 h:

```
etiquetas: ["app","level","namespace"]
namespace: ["kafka","observability","ticketera"]
app: ["alertmanager","alloy","apicurio-registry","entity-operator","grafana","inventario","jaeger","kafka",
      "kafka-exporter","kube-prometheus-stack-prometheus-operator","kube-state-metrics","loki",
      "opentelemetry-collector","ordenes","pagos","postgres","prometheus","prometheus-node-exporter","redis",
      "strimzi-cluster-operator"]
level: ["ERROR","INFO","WARN"]
trace_id como etiqueta: []
Streams en total: 28
  kafka: 4 streams
  observability: 15 streams
  ticketera: 9 streams
Streams de ticketera:
  {"app":"inventario","level":"ERROR","namespace":"ticketera"}
  {"app":"inventario","level":"INFO","namespace":"ticketera"}
  {"app":"inventario","level":"WARN","namespace":"ticketera"}
  {"app":"inventario","namespace":"ticketera"}
  {"app":"ordenes","namespace":"ticketera"}
  {"app":"pagos","level":"INFO","namespace":"ticketera"}
  {"app":"postgres","namespace":"ticketera"}
  {"app":"redis","namespace":"ticketera"}
  {"app":"apicurio-registry","namespace":"ticketera"}
```

Los streams sin `level` son líneas que no son JSON:

- En Inventario, la única es la que la JVM escribe antes de que arranque el logging: `Picked up JAVA_TOOL_OPTIONS: -XX:MaxRAMPercentage=60 -XX:+ExitOnOutOfMemoryError`.
- En Órdenes, todas: corre la versión de la práctica 3, con el formato de texto de Spring (`2026-12-23T21:26:08.421Z  INFO 1 --- [productor-ordenes] …`).
- PostgreSQL, Redis y Apicurio escriben en texto.

## 5. Cuántos trace_id hay

```
16:56:31 LogQL: count(sum by (trace_id) (count_over_time({namespace="ticketera"} | json | trace_id!="" [1h])))
389
```

En una hora, los logs de `ticketera` llevan 389 `trace_id` distintos, casi todos del ensayo de las 15:56 a las 16:00. Como etiqueta, cada uno abriría al menos un stream: más de 389 por hora contra los 9 de ahora, y sin techo, porque cada compra trae uno nuevo.

## 6. Series de Prometheus

`/api/v1/query` y `/api/v1/status/tsdb` a las 16:56:31:

```
PromQL: count by (__name__) ({__name__=~"ticketera_.+"})
  ticketera_asientos_disponibles             4
  ticketera_asientos_reservados              4
  ticketera_asientos_vendidos_total          1
  ticketera_payments_approved_total          1
  ticketera_payments_rejected_total          1
  ticketera_request_duration_seconds_bucket  96
  ticketera_request_duration_seconds_count   8
  ticketera_request_duration_seconds_max     2
  ticketera_request_duration_seconds_sum     8
  ticketera_requests_total                   8
  ticketera_reservations_total               4
  ticketera_resiliencia_entrada_activas      2
  ticketera_resiliencia_entrada_limite       2
  ticketera_resiliencia_entrada_rechazos_total 2
  ticketera_trace_exports_total              2
PromQL: count({__name__=~"ticketera_.+"}) -> 145
valores de service: ["inventario","pagos"]
valores de method:  ["ProcesarOrden","ReservarAsiento"]
valores de code:    ["ABORTED","ALREADY_EXISTS","FAILED_PRECONDITION","INTERNAL","INVALID_ARGUMENT","OK","UNAVAILABLE"]
valores de result:  ["created","error","ok","rejected","unavailable"]
etiquetas de las series ticketera_*:
  ["__name__","code","container","endpoint","evento_id","instance","job","le","method","name","namespace","pod",
   "result","service"]

series en memoria (todo Prometheus): 50814
métricas con más series:
  apiserver_request_body_size_bytes_bucket  3328
  apiserver_request_duration_seconds_bucket 3020
  etcd_request_duration_seconds_bucket      2490
etiquetas con más valores:
  __name__ 2365   name 892   le 327
Inventario, series de ticketera_request_duration_seconds_bucket:
  ReservarAsiento OK                   12
  ReservarAsiento FAILED_PRECONDITION  12
```

A las 17:05, con el pod de Inventario recién reiniciado, una sola combinación de Inventario (`ReservarAsiento`, `OK`) tenía 15 series: 12 buckets (los 11 límites del contrato más `+Inf`), `_count`, `_sum` y `_max`, que agrega Micrometer. Pagos no publica `_max`: 14 por combinación.

`evento_id` es la única etiqueta con un id: la llevan los gauges de asientos, una serie por evento. Los asientos sembrados son de 4 eventos (`servicios/inventario/fixtures/asientos.csv`). `name` es el nombre del límite de concurrencia de Inventario: `inventario-publico` o `inventario-interno`.

## 7. Endpoint OTLP equivocado en Inventario

`scripts/fallas.sh otlp-romper inventario` cambia el endpoint al puerto 4999, donde nadie escucha, y reinicia el pod:

```
17:04:28 inventario: otlp=http://otel-collector.observability:4999 latencia=0s errores=0
17:04:45 reserva con traceparent; trace_id: 17bb7559d060704d51dab93a20da4ed8
17:05:25 Jaeger, traza 17bb7559d060704d51dab93a20da4ed8: no está
LogQL: {namespace="ticketera", app="inventario", level="ERROR"} |~ "(?i)export"
ERROR io.opentelemetry.exporter.otlp.internal.GrpcExporter Failed to export 2 spans. The request could not be executed.
LogQL: {namespace="ticketera"} |= "17bb7559d060704d51dab93a20da4ed8"
inventario INFO Llamada gRPC terminada
```

La reserva funcionó y su log tiene el `trace_id`, pero Jaeger no tiene esa traza: el enlace del log lleva a una traza vacía. Corrección y verificación:

```
17:05:25 scripts/fallas.sh otlp-restaurar inventario
deployment "inventario" successfully rolled out
trace_id: 22be1348989d98f69b09aa36836f9e1f
Jaeger, traza 22be1348989d98f69b09aa36836f9e1f: inventario
```

## 8. Limitaciones

- Órdenes no estaba instrumentado: no hay una compra que pase por los tres servicios. Las trazas de Inventario empiezan en el `traceparent` de `grpcurl`, y las de Pagos en el emisor sintético.
- El kube-prometheus-stack es el provisional del ensayo del diagnóstico guiado: lo que dependa de los values del integrante 1 se vuelve a comprobar con los suyos.
- Inventario no publica una métrica de exportaciones fallidas; Pagos sí (`ticketera_trace_exports_total`). En Inventario esa falla se ve en los logs `ERROR` de `GrpcExporter`, también en el panel de advertencias y errores del dashboard `ticketera-servicios`.
