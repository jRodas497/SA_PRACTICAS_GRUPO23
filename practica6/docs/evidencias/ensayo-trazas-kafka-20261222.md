# Ensayo de trazas y Kafka, 22 de diciembre de 2026

Salidas copiadas de la terminal, en el clúster local `ticketera-p6`. Órdenes e Inventario corrían con las versiones de las prácticas 3 y 5, sin trazas. **No reemplaza la prueba integrada** ni las capturas de Grafana del diagnóstico guiado.

Prometheus se instaló solo para este ensayo, con el chart kube-prometheus-stack 96.9.3 y sin Grafana ni Alertmanager, y después se quitó.

| Prueba | Resultado |
|---|---|
| `scripts/levantar.sh` sobre un clúster nuevo | Termina sin errores en 5 min 35 s, con las imágenes ya construidas |
| Pruebas automáticas de Pagos (`go vet`, `go test`) | Pasan |
| Una compra sintética es una sola traza a través de Kafka | Correcto |
| Lag real del grupo `pagos` | Correcto: 0, 30, 0 |
| Prometheus encuentra el Kafka Exporter, el Collector y Jaeger | Correcto: `up` vale 1 en los tres |
| Endpoint OTLP equivocado en Pagos | Falta solo el tramo de Pagos; se recupera |
| Collector detenido | `up` vale 0, las compras se siguen cobrando; se recupera |
| Latencia y errores controlados en Pagos | Visibles en la traza, los logs y las métricas |
| Compra real de Órdenes a Pagos | Se cobra; la traza empieza en Pagos porque Órdenes aún no manda `traceparent` |

## Una sola traza a través de Kafka

```text
$ scripts/probar-traza.sh
Traza ab5066e30347e5a18e0a82f6f460854f; servicios esperados: emisor-sintetico pagos
emisor-sintetico	compra sintética	16.559 ms
emisor-sintetico	send ordenes.creadas	16.534 ms
pagos	process ordenes.creadas	16.113 ms
pagos	cobrar orden	1.5 ms
pagos	send pagos.procesados	3.528 ms
Correcto: una sola traza con emisor-sintetico pagos
```

## Lag

```text
$ scripts/probar-lag.sh 30
Con Pagos al día:
  14:53:43 lag=0
Pagos detenido; 30 compras sintéticas:
  14:53:45 lag=30
Pagos restaurado:
  14:53:45 lag=30
  14:53:47 lag=30
  14:53:49 lag=0
Correcto: el lag subió a 30 y volvió a 0
```

## Endpoint OTLP equivocado

Después de `scripts/fallas.sh otlp-romper pagos`:

```text
Traza 91b264b1fd52ea757b13205e72fc4b82; servicios esperados: emisor-sintetico pagos
emisor-sintetico	compra sintética	15.431 ms
emisor-sintetico	send ordenes.creadas	15.404 ms
La traza está incompleta: falta pagos

ticketera_trace_exports_total{service="pagos", result="error"} = 1
ticketera_trace_exports_total{service="pagos", result="ok"} = 0
```

Log de Pagos, con el destino equivocado (se omite el final):

```json
{"time":"2026-12-22T20:54:48.36628042Z","level":"ERROR","message":"OpenTelemetry no pudo exportar las trazas","service":"pagos","endpoint":"http://otel-collector.observability:4999","error":"traces export: exporter export timeout: ..."}
```

Después de `scripts/fallas.sh otlp-restaurar pagos`, `probar-traza.sh` volvió a terminar en `Correcto`.

## Collector detenido

Con el Collector en 0 réplicas durante unos 45 segundos y cuatro compras:

```text
up{job="otel-collector"} or absent(up{job="otel-collector"}) - 1  = 0
ticketera_trace_exports_total{service="pagos", result="error"} = 4
```

En el primer ensayo, Pagos seguía sin entregar trazas más de 30 segundos después de restaurar el Collector: gRPC espacia cada vez más los intentos de conexión. Se acotó esa espera a 5 segundos y se repitió:

```text
15:01:42
deployment "otel-collector" successfully rolled out
15:01:43
Correcto: una sola traza con emisor-sintetico pagos
15:01:51
```

## Fallas controladas en Pagos

Con `scripts/fallas.sh latencia pagos 1500ms`:

```text
pagos	process ordenes.creadas	1513.319 ms
pagos	cobrar orden	1502.548 ms
pagos	send pagos.procesados	2.79 ms
```

```json
{"time":"2026-12-22T20:58:49.790682629Z","level":"WARN","message":"latencia inyectada en la pasarela","service":"pagos","falla":"FALLA_LATENCIA","latencia":"1.5s","ordenId":"4ebf4827-9ad9-3354-ac02-51fdf1b45c1f","trace_id":"89d8710c5140b15ae8bf0d2725d2ec7e","span_id":"ac16f97441ca4f47"}
```

Con `scripts/fallas.sh errores pagos 0.3`, 40 compras normales y 4 con un monto por encima del máximo:

```text
ticketera_requests_total{code="OK"} = 27
ticketera_requests_total{code="UNAVAILABLE"} = 17
ticketera_payments_approved_total = 24
ticketera_payments_rejected_total = 3
```

Cuadra: 27 + 17 = 44 compras y 24 + 3 = 27 cobros. Una de las cuatro de monto alto cayó entre las que debían fallar, por eso los rechazos son 3. La tasa real fue 39 %, por encima del 30 % configurado: con 44 compras la variación es grande.

## Orden que agota los intentos

```text
$ kubectl -n ticketera exec deploy/pagos -- /app/emisor -prefijo falla-cobro-x-
pagos	process ordenes.creadas	624.652 ms
pagos	cobrar orden	608.961 ms	ERROR
pagos	send ordenes.dlq	2.69 ms
```

## Acceso a la reserva de Inventario

| Puerto | Llamada sin token | Respuesta |
|---|---|---|
| 9090 | `InventarioService/ReservarAsiento` | `Unauthenticated` |
| 9091 | `InventarioService/ReservarAsiento` | `Unimplemented` |
| 9091 | `InventarioInternoService/ObtenerReservaVigente` | `InvalidArgument`: responde sin pedir token |

Con la versión de la práctica 5, Órdenes no puede reservar sin un JWT. Está en la lista de pendientes del [contrato](../contrato-integracion.md#8-pendiente-de-acordar).
