# Contrato de integración de la práctica 6

Nombres, puertos y formatos que comparten Órdenes, Inventario, Pagos y el stack de observabilidad. Estado: **propuesto por el integrante 3** y completado por el integrante 2 con Inventario, logs y Grafana; lo que está en la [sección 8](#8-pendiente-de-acordar) falta confirmarlo con el equipo. Un cambio aquí lo revisan los afectados.

## Índice

1. [Clúster y namespaces](#1-clúster-y-namespaces)
2. [Servicios y puertos](#2-servicios-y-puertos)
3. [Kafka](#3-kafka)
4. [Trazas](#4-trazas)
5. [Métricas](#5-métricas)
6. [Logs](#6-logs)
7. [Fallas controladas](#7-fallas-controladas)
8. [Pendiente de acordar](#8-pendiente-de-acordar)

## 1. Clúster y namespaces

Clúster de kind `ticketera-p6`, contexto `kind-ticketera-p6`, kubeconfig propio en `~/.kube/ticketera-p6.yaml`.

| Namespace | Contenido |
|---|---|
| `ticketera` | Órdenes, Inventario, Pagos, Apicurio Registry, Redis y PostgreSQL |
| `kafka` | Strimzi, el broker y el Kafka Exporter |
| `observability` | Collector y Jaeger; aquí van también Prometheus, Alertmanager, Grafana, Loki y Alloy |

## 2. Servicios y puertos

| Componente | Dirección dentro del clúster | Puertos |
|---|---|---|
| Órdenes (Java) | `ordenes.ticketera` | 50051 gRPC, 8081 métricas |
| Inventario (Java) | `inventario.ticketera` | 9090 gRPC público, 9091 gRPC interno, 8081 métricas |
| Pagos (Go) | `pagos.ticketera` | 8081 métricas y salud; no atiende gRPC |
| Kafka | `ticketera-kafka-bootstrap.kafka` | 9092 sin TLS |
| Kafka Exporter (lag) | `ticketera-kafka-exporter.kafka` | 9404 métricas |
| Apicurio Registry | `apicurio-registry.ticketera` | 8080, ruta `/apis/ccompat/v7` |
| Redis | `redis.ticketera` | 6379 |
| PostgreSQL | `postgres.ticketera` | 5432, base `inventario` |
| Collector | `otel-collector.observability` | 4317 OTLP/gRPC, 8888 métricas |
| Jaeger | `jaeger.observability` | 16686 consulta (Grafana), 4317 OTLP, 8888 métricas |
| Loki | `loki.observability` | 3100 HTTP: recibe de Alloy y lo consulta Grafana |
| Prometheus | `prometheus-operated.observability` | 9090; el operador crea este Service sin importar el nombre del release |

Imágenes: `ticketera/<servicio>:p6`, cargadas en el nodo. Manifiestos: `infra/apps/<servicio>.yaml`.

Jaeger queda en la versión 2.20.0 (chart 4.13.1). Desde la 2.21 Jaeger ya no atiende `/api/services`, que usa el datasource de Grafana: con la 2.23.0 la prueba del datasource falla con `404 Not Found`, aunque `/api/traces/<id>` siga respondiendo.

### Reserva en Inventario

Inventario es el de la fase 2 (tag `v2.0.0` del proyecto), copiado en `servicios/inventario` con sus propios módulos de Maven. En el clúster corre sin Keycloak (`TICKETERA_SEGURIDAD_HABILITADA=false`) y sin publicar sus eventos en Kafka (`TICKETERA_EVENTOS_HABILITADO=false`), las dos en `infra/apps/inventario.yaml`.

| Dato | Valor |
|---|---|
| Método | `ticketera.v1.InventarioService/ReservarAsiento` en `inventario.ticketera:9090`, sin token |
| Campos | `evento_id`, `asiento_id` y `request_id`. Órdenes manda su `idempotency_key` como `request_id`: repetirlo devuelve la misma reserva |
| Comprador | Metadata `x-comprador-id`; si no viene, `comprador-demo` |
| Asiento ocupado | `FAILED_PRECONDITION` con razón `ASIENTO_NO_DISPONIBLE`. La reserva vence a los 10 minutos y el asiento se libera |
| Asientos válidos | Los 1 216 de [`servicios/inventario/fixtures/asientos.csv`](../servicios/inventario/fixtures/asientos.csv) (`evento_id,asiento_id`) |

Los tres Services tienen las etiquetas `app.kubernetes.io/part-of: ticketera` y `app.kubernetes.io/name: <servicio>`, y el puerto de métricas se llama `metricas`. Con eso alcanza un ServiceMonitor por servicio; solo cambia la ruta:

| Servicio | Ruta de métricas |
|---|---|
| Pagos | `/metrics` |
| Órdenes e Inventario | `/actuator/prometheus` (la de Spring Boot; Inventario ya la expone) |

El ServiceMonitor necesita `honorLabels: true`. Las métricas ya traen la etiqueta `service`; sin esa opción Prometheus la renombra a `exported_service`.

### Órdenes

Órdenes parte de `practica3/producer` y está en `servicios/ordenes`. Detalle: [servicios/ordenes/README.md](../servicios/ordenes/README.md).

| Dato | Valor |
|---|---|
| Método | `ticketera.v1.OrdenesService/CrearOrden` en `ordenes.ticketera:50051`; salud gRPC estándar en el mismo puerto |
| Asiento | El campo `asiento` conserva el nombre y acepta el `asiento_id` de Inventario (1 a 64 caracteres `A-Z`, `a-z`, `0-9` o `-`) |
| Respuesta | La de la práctica 3 más `reserva_id` (campo 8) |
| Inventario | `INVENTARIO_ADDR` (`inventario:9090`) y plazo `INVENTARIO_PLAZO` (`5s`), holgado para que una latencia inyectada se vea como latencia |
| Orden de los pasos | Reserva y, solo si reservó, publica. Un error de Inventario se devuelve con el mismo estado y sus detalles, sin publicar |
| Kafka caído | `UNAVAILABLE`; el reintento con la misma `idempotency_key` recibe la misma reserva y el mismo `ordenId` |
| `ConfirmarReserva` | Órdenes no la llama; la reserva vence a los 10 minutos |

## 3. Kafka

| Dato | Valor |
|---|---|
| Entrada de Pagos | tópico `ordenes.creadas`, 3 particiones |
| Consumer group de Pagos | `pagos` |
| Salida de Pagos | `pagos.procesados`, 3 particiones |
| Errores de Pagos | `ordenes.dlq`, 1 partición |
| Clave | `ordenId` |
| Valor | Avro con el formato de Confluent; esquemas en [`schemas/`](../schemas/) |
| Header obligatorio en `ordenes.creadas` | `traceparent` |

Pagos valida que `ordenId` sea el UUID v3 de `"orden:" + idempotencyKey`, igual que en la práctica 3. Si no coincide, la orden va a la DLQ.

## 4. Trazas

- Protocolo único: **OTLP/gRPC en el puerto 4317**. El Collector no abre el 4318.
- Propagación: W3C `traceparent`, en la metadata de gRPC y en los headers de Kafka.
- `service.name`: `ordenes`, `inventario` y `pagos`.
- Muestreo: `parentbased_traceidratio` con `1.0`. Órdenes decide y los demás respetan la marca del `traceparent`.

Los SDK de Go y de Java leen estas variables, que ya están en los manifiestos:

| Variable | Valor | Dónde |
|---|---|---|
| `OTEL_SERVICE_NAME` | nombre del servicio | Deployment |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | `http://otel-collector.observability:4317` | Deployment |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `grpc` | ConfigMap |
| `OTEL_TRACES_SAMPLER`, `OTEL_TRACES_SAMPLER_ARG` | `parentbased_traceidratio`, `1.0` | ConfigMap |
| `OTEL_METRICS_EXPORTER`, `OTEL_LOGS_EXPORTER` | `none` | ConfigMap |

Lo que Órdenes debe cumplir para que la compra sea una sola traza: el span `PRODUCER` del envío tiene que estar activo cuando se escribe el header, y tiene que ser descendiente del span de `CrearOrden`. Así queda: `SERVER` `ticketera.v1.OrdenesService/CrearOrden`, su hijo manual `ordenes.crear_orden`, y debajo de ese el `CLIENT` `ticketera.v1.InventarioService/ReservarAsiento` y el `PRODUCER` `send ordenes.creadas`.

## 5. Métricas

| Métrica | Tipo | Etiquetas | Dueño |
|---|---|---|---|
| `ticketera_requests_total` | counter | `service`, `method`, `code` | los tres |
| `ticketera_request_duration_seconds` | histogram | `service`, `method`, `code` | los tres |
| `ticketera_orders_created_total` | counter | `service` | Órdenes |
| `ticketera_payments_rejected_total` | counter | `service` | Pagos |
| `ticketera_payments_approved_total` | counter | `service` | Pagos |
| `ticketera_trace_exports_total` | counter | `service`, `result` (`ok`, `error`) | Pagos |
| `ticketera_reservations_total` | counter | `service`, `result` (`created`, `unavailable`, `rejected`, `error`) | Inventario |
| `ticketera_asientos_disponibles`, `ticketera_asientos_reservados` | gauge | `service`, `evento_id` | Inventario |
| `kafka_consumergroup_lag` | gauge | `consumergroup`, `topic`, `partition` | Kafka Exporter |

- `method`: el método gRPC sin el paquete (`CrearOrden`, `ReservarAsiento`). Pagos usa solo `ProcesarOrden`.
- `code`: los códigos de gRPC en mayúsculas. **Todo lo que no es `OK` es un error.** Eso incluye el asiento ocupado de Inventario (`FAILED_PRECONDITION`): el generador de tráfico tiene que pedir asientos libres para no disparar la alerta de errores. Por eso `scripts/generar-trafico.sh` recorre en orden `servicios/inventario/fixtures/asientos.csv` a 1 compra por segundo, y la vuelta completa tarda más que una reserva. `ticketera_reservations_total` separa ese rechazo (`unavailable`) de las fallas (`error`).
- Buckets, en segundos e iguales en los tres: `0.005 0.01 0.025 0.05 0.1 0.25 0.5 1 2.5 5 10`.
- Ninguna etiqueta lleva ids de usuario, orden, asiento o traza.
- La llamada de Órdenes a Inventario no se cuenta en Órdenes: `ReservarAsiento` solo aparece con `service="inventario"`.

Prometheus, Alertmanager y Grafana son el kube-prometheus-stack 96.9.3 con el release `kube-prometheus-stack`, instalado con `scripts/instalar-metricas.sh`. Alertas, todas con `sistema: ticketera` y la anotación `dashboard`:

| Alerta | Condición |
|---|---|
| `TicketeraErroresAltos` | errores sobre el 5 % durante 5 minutos, por servicio |
| `TicketeraP95Alto` | p95 sobre 0.5 s durante 2 minutos, por servicio |
| `TicketeraPodReiniciandose` | algún reinicio en `ticketera`, `kafka` u `observability` en los últimos 10 minutos |
| `TicketeraServicioSinMetricas` | target de un servicio abajo o ausente durante 2 minutos |
| `TicketeraCollectorCaido` | target `otel-collector` abajo o ausente durante 2 minutos |

Reglas, canales y verificación: [métricas y alertas](metricas-y-alertas.md).

Consultas listas para el dashboard y las alertas:

```promql
# Tasa de errores por servicio
sum by (service) (rate(ticketera_requests_total{code!="OK"}[5m])) / sum by (service) (rate(ticketera_requests_total[5m]))
# p95 por servicio y método
histogram_quantile(0.95, sum by (service, method, le) (rate(ticketera_request_duration_seconds_bucket[5m])))
# Pagos rechazados por minuto
sum(rate(ticketera_payments_rejected_total[5m])) * 60
# Lag de Pagos
sum by (consumergroup, topic) (kafka_consumergroup_lag{consumergroup="pagos", topic="ordenes.creadas"})
```

Salud de las trazas, para diagnosticar solo con Grafana:

```promql
up{job="otel-collector"} or absent(up{job="otel-collector"}) - 1      # 0: Collector caído o sin target
sum by (service) (rate(ticketera_trace_exports_total{result="error"}[5m]))   # servicio que no logra exportar
```

## 6. Logs

Una línea JSON por evento en stdout, con `level` (`INFO`, `WARN`, `ERROR`), `service`, `message`, `trace_id` y `span_id`. Los dos ids solo faltan en lo que ocurre fuera de una compra, como el arranque.

Alloy toma las etiquetas de Loki así: `namespace` del pod, `app` de `app.kubernetes.io/name` y `level` del JSON, pasado a mayúsculas (`info` o `warning` de Jaeger y otras bibliotecas quedan `INFO` y `WARN`). Una línea que no es JSON llega sin `level`. Loki es monolítico, guarda 72 h y se instala con `scripts/instalar-logs.sh`. Consulta de los logs de una traza:

```logql
{namespace="ticketera"} | json | trace_id="<trace_id>"
```

Fuentes de datos de Grafana, con estos UID: `prometheus`, `loki`, `jaeger` y `alertmanager`. URL de Jaeger: `http://jaeger.observability:16686`. La etiqueta `app` de Loki es el `service.name` de cada servicio; el salto de traza a logs busca el `trace_id` en `{namespace="ticketera"}`, así que trae los logs de todos los servicios de la traza.

Los datasources y los dashboards (`ticketera-servicios`, `ticketera-kubernetes` y `ticketera-negocio`) están como código en [`observabilidad/grafana/`](../observabilidad/grafana/): ConfigMaps que carga el sidecar del Grafana del kube-prometheus-stack. El stack se instala con `-f observabilidad/grafana/values-kube-prometheus-stack.yaml`, que apaga los datasources de Prometheus y Alertmanager que trae el chart; `datasources.yaml` los define con los mismos UID. Enlace para las alertas: `/d/ticketera-servicios?var-service=<servicio>`; la notificación le antepone `GRAFANA_URL` (`http://localhost:3000` por defecto).

## 7. Fallas controladas

| Variable | Formato | Apagada | Qué hace |
|---|---|---|---|
| `FALLA_LATENCIA` | duración: `800ms`, `2s` | `0s` | Espera antes de la operación de negocio |
| `FALLA_TASA_ERRORES` | número de 0 a 1 | `0` | Fracción de peticiones que falla |

Go y Spring leen el mismo formato de duración. Cada falla provocada escribe un log `WARN` con su `trace_id`; ese log explica la causa durante el diagnóstico. En Inventario las dos se aplican en `ReservarAsiento`, dentro del span `inventario.reservar_asiento`, y el error provocado es `INTERNAL` con razón `FALLA_CONTROLADA`. En Órdenes se aplican en `CrearOrden`, dentro de `ordenes.crear_orden` y antes de reservar, con el mismo error. Se cambian con [`scripts/fallas.sh`](../scripts/fallas.sh).

Para probar Pagos sin tocar variables: un `monto` mayor que `10000000` sale rechazado, y una `idempotencyKey` que empieza con `falla-cobro-x-` agota los intentos y va a la DLQ. La letra importa: con un dígito después de `falla-cobro-`, el cobro falla solo esa cantidad de veces.

## 8. Pendiente de acordar

| Tema | Propuesta | Con quién |
|---|---|---|
| Umbral de p95 | 0.5 s en `TicketeraP95Alto`; confirmarlo con la línea base del tráfico real en el clúster | Equipo |

Quedó acordado y ya está en las secciones de arriba: `INVENTARIO_ADDR`, el release `kube-prometheus-stack`, Órdenes desde `practica3/producer` y el Grafana del stack con los dos archivos de values y `honorLabels: true`.
