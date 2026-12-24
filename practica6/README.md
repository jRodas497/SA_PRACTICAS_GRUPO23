# Práctica 6 — Ticketera: observabilidad

Métricas, logs y trazas de la Ticketera con Prometheus, Loki, Jaeger y Grafana, en un clúster local de kind. Software Avanzado, grupo 23, diciembre de 2026.

## Índice

1. [Introducción](#introducción)
2. [Servicios](#servicios)
3. [Diagrama del flujo de señales](#diagrama-del-flujo-de-señales)
4. [Catálogo de métricas](#catálogo-de-métricas)
5. [Logs](#logs)
6. [Trazas](#trazas)
7. [Correlación y dashboards](#correlación-y-dashboards)
8. [Alertas](#alertas)
9. [Diagnóstico guiado y troubleshooting](#diagnóstico-guiado-y-troubleshooting)
10. [Matriz de decisiones técnicas](#matriz-de-decisiones-técnicas)
11. [Cómo levantarlo](#cómo-levantarlo)
12. [Documentos](#documentos)
13. [Estado de la entrega](#estado-de-la-entrega)
14. [Conclusiones](#conclusiones)

## Introducción

Una compra pasa por tres servicios: Órdenes la recibe, reserva el asiento en Inventario por gRPC y publica la orden en Kafka, de donde la toma Pagos. Si la compra se vuelve lenta o falla, hay que saber en cuál de los tres pasó y por qué, sin entrar a cada pod.

Esta práctica instrumenta los tres servicios con las tres señales: métricas RED (tasa, errores y duración), logs JSON con el `trace_id` y trazas con OpenTelemetry. Todo se consulta en un solo Grafana, que salta de un log a su traza y de una traza a sus logs, y las alertas avisan con un enlace al dashboard del servicio. El diagnóstico de cada falla se ensaya usando solo Grafana.

## Servicios

| | Órdenes | Inventario | Pagos |
|---|---|---|---|
| Responsable | Integrante 1 | Integrante 2 | Integrante 3 |
| Lenguaje | Java 21, Spring Boot | Java 21, Spring Boot | Go |
| Recibe | gRPC `CrearOrden`, :50051 | gRPC `ReservarAsiento`, :9090 | Kafka, tópico `ordenes.creadas` |
| Métricas | :8081 `/actuator/prometheus` | :8081 `/actuator/prometheus` | :8081 `/metrics` |
| Span manual | `ordenes.crear_orden` | `inventario.reservar_asiento` | `cobrar orden` |
| Detalle | [servicios/ordenes/README.md](servicios/ordenes/README.md) | [servicios/inventario/README.md](servicios/inventario/README.md) | [servicios/pagos/README.md](servicios/pagos/README.md) |

Los tres corren en el namespace `ticketera`; Kafka en `kafka`; Prometheus, Alertmanager, Grafana, Loki, Alloy, el Collector y Jaeger en `observability`. Nombres, puertos y formatos compartidos: [contrato de integración](docs/contrato-integracion.md).

## Diagrama del flujo de señales

![Diagrama del flujo de señales](docs/diagramas/flujo-senales.png)

Fuente editable: [docs/diagramas/flujo-senales.drawio](docs/diagramas/flujo-senales.drawio), se abre con draw.io.

| Señal | Sale de | Pasa por | Se guarda en | Se consulta con |
|---|---|---|---|---|
| Métricas | `/actuator/prometheus` y `/metrics` de cada servicio; Kafka Exporter; kubelet y kube-state-metrics; métricas propias del Collector y de Jaeger | ServiceMonitors: Prometheus las lee (*pull*) | Prometheus | PromQL |
| Logs | stdout de cada pod, una línea JSON por evento | Alloy, un pod por nodo | Loki, 72 h | LogQL |
| Trazas | SDK de OpenTelemetry de cada servicio; el contexto viaja en el `traceparent` de gRPC y de Kafka | Collector, OTLP/gRPC :4317 | Jaeger, en memoria | API de Jaeger desde Grafana |
| Alertas | PrometheusRule evaluadas por Prometheus | Alertmanager: agrupa y enruta | Canal de notificación | Alerting de Grafana y el enlace al dashboard |

## Catálogo de métricas

| Métrica | Tipo | Etiquetas | Para qué sirve | La publica |
|---|---|---|---|---|
| `ticketera_requests_total` | counter | `service`, `method`, `code` | Peticiones por segundo y tasa de errores: todo `code` distinto de `OK` es error | Los tres servicios |
| `ticketera_request_duration_seconds` | histogram | `service`, `method`, `code` | p50, p95 y p99 por método | Los tres servicios |
| `ticketera_orders_created_total` | counter | `service` | Órdenes por minuto | Órdenes |
| `ticketera_payments_approved_total` | counter | `service` | Pagos aprobados por minuto | Pagos |
| `ticketera_payments_rejected_total` | counter | `service` | Pagos rechazados por minuto | Pagos |
| `ticketera_trace_exports_total` | counter | `service`, `result` | Si Pagos logra entregar sus trazas al Collector | Pagos |
| `ticketera_reservations_total` | counter | `service`, `result` | Reservas creadas, con asiento ocupado, rechazadas o con error | Inventario |
| `ticketera_asientos_disponibles`, `ticketera_asientos_reservados` | gauge | `service`, `evento_id` | Ocupación de cada evento | Inventario |
| `kafka_consumergroup_lag` | gauge | `consumergroup`, `topic`, `partition` | Compras que esperan cobro; se ve aunque Pagos esté caído | Kafka Exporter |
| `otelcol_receiver_accepted_spans`, `otelcol_exporter_sent_spans`, `otelcol_exporter_queue_size` | counter, gauge | | Si el Collector recibe y entrega spans | Collector |
| `container_cpu_usage_seconds_total`, `container_memory_working_set_bytes`, `kube_pod_container_status_restarts_total` | counter, gauge | `namespace`, `pod`, `container` | CPU, memoria y reinicios de cada pod | kubelet y kube-state-metrics |

- Los buckets del histograma son iguales en los tres servicios, en segundos: `0.005 0.01 0.025 0.05 0.1 0.25 0.5 1 2.5 5 10`. Así se pueden comparar y sumar.
- Ninguna etiqueta lleva ids de usuario, orden o traza. `evento_id` es la excepción acotada: 4 eventos, una serie por evento.
- Medido en el clúster el 23/12: 145 series `ticketera_*` de 50 814 en Prometheus. Detalle: [cardinalidad](docs/logs-y-grafana.md#5-cardinalidad).

Consultas de cada panel: [contrato, sección 5](docs/contrato-integracion.md#5-métricas) y [`generar-dashboards.py`](observabilidad/grafana/generar-dashboards.py).

## Logs

Cada servicio escribe en stdout una línea JSON con `level`, `service`, `message`, `trace_id` y `span_id`. Alloy la lee y la manda a Loki con tres etiquetas: `namespace`, `app` y `level`. Los ids quedan dentro de la línea y se buscan con LogQL:

```logql
{namespace="ticketera"} |= "<trace_id>"                     # la compra completa, de todos los servicios
{namespace="ticketera", level="WARN"} |= "FALLA_"           # la causa de una falla provocada
{namespace="ticketera", app="inventario"} |= "Llamada gRPC terminada" | json | duracionMs > 1000
```

Recolección, catálogo de consultas y cardinalidad: [Inventario, logs y Grafana](docs/logs-y-grafana.md).

## Trazas

Órdenes empieza la traza de la compra y la propaga con el header W3C `traceparent`: en la metadata de gRPC hacia Inventario y en los headers de Kafka hacia Pagos. Inventario y Pagos la continúan con el mismo `trace_id`. Los tres envían sus spans al Collector por OTLP/gRPC y el Collector los entrega a Jaeger. Se guarda el 100 % de las trazas (`parentbased_traceidratio` con `1.0`).

Collector, Jaeger, muestreo, lag y recuperación: [Trazas, Kafka e infraestructura](docs/trazas-e-infraestructura.md).

## Correlación y dashboards

| Salto | Cómo |
|---|---|
| Log → traza | Enlace **Ver traza en Jaeger** en cada log, a partir de su `trace_id` |
| Traza → logs | Botón **Related logs** en cada span: los logs de toda la compra |
| Alerta → dashboard | La alerta trae `/d/ticketera-servicios?var-service=<servicio>` |

Tres dashboards, cargados como código desde [`observabilidad/grafana/`](observabilidad/grafana/): `ticketera-servicios` (RED por servicio y método), `ticketera-kubernetes` (CPU, memoria y reinicios) y `ticketera-negocio` (órdenes, pagos, lag y reservas). Variables por servicio, método y namespace. Datasources, paneles y cómo recuperarlos: [observabilidad/README.md](observabilidad/README.md).

## Alertas

Cinco alertas en la PrometheusRule `ticketera`: errores sobre el 5 % durante 5 minutos, p95 sobre 0.5 s durante 2 minutos, pods que se reinician, un servicio sin métricas y el Collector caído. Las dos últimas también disparan cuando el target desaparece, no solo con `up` en 0. Alertmanager las agrupa por alerta y servicio y manda solo las de la ticketera al canal elegido (Discord, Telegram o correo), con el enlace al dashboard. Reglas, canales, tráfico y verificación: [métricas y alertas](docs/metricas-y-alertas.md).

## Diagnóstico guiado y troubleshooting

El diagnóstico se hace en Grafana: la alerta o el dashboard señalan el servicio, la traza el tramo y los logs de esa traza la causa. Pasos de cada caso: [diagnóstico guiado](docs/diagnostico-guiado.md) y [fallas de trazas](docs/trazas-e-infraestructura.md#7-fallas-y-recuperación).

| Escenario | Qué se ve en Grafana | Corrección | Ensayado |
|---|---|---|---|
| Falla escondida en Inventario | p95 o errores arriba en `ticketera-servicios`; un span lento o en rojo; log `WARN` con `FALLA_LATENCIA` o `FALLA_TASA_ERRORES` | `scripts/fallas.sh latencia inventario 0s` o `errores inventario 0` | 23/12, [primer ensayo](docs/evidencias/diagnostico-guiado-20261223.md) y [con el stack definitivo](docs/evidencias/ensayo-local-completo-20261223.md#latencia-en-inventario) |
| Fuente de datos borrada | Paneles sin datos y `Data source not found`; el datasource falta en la lista | `scripts/datasources.sh restaurar` | 23/12, [evidencia](docs/evidencias/diagnostico-guiado-20261223.md#3-fuente-de-datos-borrada) |
| Collector detenido | Ninguna traza nueva de ningún servicio; `up{job="otel-collector"}` en 0 | `scripts/fallas.sh collector-restaurar` | 22/12, [evidencia](docs/evidencias/ensayo-trazas-kafka-20261222.md#collector-detenido); 23/12 con la alerta, [evidencia](docs/evidencias/ensayo-local-completo-20261223.md#collector-detenido) |
| Endpoint OTLP equivocado | Falta el tramo de un servicio; sus logs dicen que no pudo exportar | `scripts/fallas.sh otlp-restaurar <servicio>` | Pagos el 22/12; Inventario y Órdenes el 23/12, [evidencia](docs/evidencias/logs-y-correlacion-20261223.md#7-endpoint-otlp-equivocado-en-inventario) y [evidencia](docs/evidencias/ensayo-local-completo-20261223.md#endpoint-otlp-equivocado-en-órdenes) |
| ServiceMonitor con el selector cambiado | Un servicio sin series RED; su target desaparece y dispara `TicketeraServicioSinMetricas` | Volver a aplicar `observabilidad/prometheus/servicemonitors.yaml` | 23/12, [evidencia](docs/evidencias/ensayo-local-completo-20261223.md#selector-del-servicemonitor-cambiado) |
| Ruta de Alertmanager rota | Regla en *Firing* sin notificación | Corregir la ruta o el receptor y repetir `scripts/instalar-metricas.sh` | 23/12, [evidencia](docs/evidencias/ensayo-local-completo-20261223.md#ruta-de-alertmanager-rota) |

## Matriz de decisiones técnicas

**¿Por qué no se usa el id del usuario como etiqueta en Prometheus?** Cada valor distinto de una etiqueta crea series nuevas, y cada serie ocupa memoria e índice. Una combinación de servicio, método y código del histograma ya son 14 series; con el id del comprador, 10 000 compradores serían 140 000 series por método y código, y crecerían con cada usuario nuevo. Las preguntas de las métricas son por servicio y por método, no por persona. Para seguir a un usuario o a una compra, el id está en los logs y en los atributos del span, que no se indexan así. Lo mismo vale para Loki: el `trace_id` como etiqueta habría abierto más de 389 streams en una hora, contra 28 en total.

**¿Qué se pierde con el muestreo de trazas y cómo se decide cuánto muestrear?** La decisión se toma al empezar la compra, cuando nadie sabe si va a fallar: con 10 % se pierden 9 de cada 10 errores, y el enlace de log a traza lleva a trazas que no existen. Las métricas no cambian, porque se cuentan aparte. Para decidir: se calcula el volumen (compras por segundo × spans por compra × tamaño × retención), se baja la tasa hasta que quepa y se comprueba que todavía quedan ejemplos del caso más raro. Aquí se guarda el 100 %: hay pocas compras por segundo y en la calificación hay que poder abrir cualquiera.

Las demás decisiones, con lo que se descartó:

- Trazas, Kafka y clúster: [trazas-e-infraestructura.md, sección 8](docs/trazas-e-infraestructura.md#8-decisiones-técnicas).
- Logs, Grafana y correlación: [logs-y-grafana.md, sección 9](docs/logs-y-grafana.md#9-decisiones-técnicas).
- Métricas, alertas y tráfico: [metricas-y-alertas.md, sección 9](docs/metricas-y-alertas.md#9-decisiones-técnicas).

## Cómo levantarlo

Herramientas y versiones probadas: [trazas-e-infraestructura.md, sección 3](docs/trazas-e-infraestructura.md#3-levantar-el-entorno). Desde esta carpeta:

```bash
scripts/levantar.sh                     # imágenes, clúster, métricas, Kafka, trazas, logs y servicios
export KUBECONFIG=~/.kube/ticketera-p6.yaml
scripts/probar-traza.sh                 # compra sintética: una sola traza a través de Kafka
scripts/datasources.sh estado           # los cuatro datasources de Grafana y su prueba de conexión
kubectl -n observability port-forward svc/kube-prometheus-stack-grafana 3000:80    # Grafana en localhost:3000
scripts/generar-trafico.sh iniciar      # 1 compra por segundo durante 30 minutos
scripts/verificar.sh                    # targets, reglas, Alertmanager, métricas, lag y órdenes
```

Lo que pide el equipo, medido en el [ensayo completo](docs/evidencias/ensayo-local-completo-20261223.md): Linux con Docker (no Podman), unos 6 GB de RAM libres (el nodo usa 4,5 GB con todo y el tráfico), unos 20 GB de disco libres y conexión a Internet la primera vez, para descargar las imágenes y los charts. `levantar.sh` tardó 10 min 23 s con las imágenes de los servicios en caché; la primera vez, construirlas suma unos 6 minutos.

`levantar.sh` instala también el kube-prometheus-stack (Prometheus, Alertmanager y Grafana) con `scripts/instalar-metricas.sh`, y para eso necesita `GRAFANA_ADMIN_PASSWORD`: se copia `.env.example` a `.env` y se completa ([métricas y alertas, sección 1](docs/metricas-y-alertas.md#1-instalación)). Para apagar sin perder nada: `docker stop ticketera-p6-control-plane`; para volver, `scripts/crear-cluster.sh`.

## Documentos

| Documento | Contenido | Responsable |
|---|---|---|
| [docs/contrato-integracion.md](docs/contrato-integracion.md) | Nombres, puertos, tópicos, métricas, formato de logs, UID de datasources y fallas | Todos |
| [docs/trazas-e-infraestructura.md](docs/trazas-e-infraestructura.md) | Pagos, clúster, Kafka, Collector, Jaeger, muestreo, lag y fallas de trazas | Integrante 3 |
| [docs/logs-y-grafana.md](docs/logs-y-grafana.md) | Inventario, Loki, Alloy, LogQL, cardinalidad, correlación y Grafana | Integrante 2 |
| [docs/diagnostico-guiado.md](docs/diagnostico-guiado.md) | Pasos del diagnóstico de Inventario y de la fuente de datos borrada | Integrante 2, para todos |
| [observabilidad/README.md](observabilidad/README.md) | Instalación y configuración de Loki, Alloy, datasources y dashboards | Integrante 2 |
| [docs/metricas-y-alertas.md](docs/metricas-y-alertas.md) | Prometheus, ServiceMonitors, alertas, Alertmanager, generador de tráfico y verificación | — |

Evidencia:

- [Trazas y Kafka, 22/12](docs/evidencias/ensayo-trazas-kafka-20261222.md)
- [Diagnóstico guiado, 23/12](docs/evidencias/diagnostico-guiado-20261223.md): 14 capturas de Grafana
- [Logs, cardinalidad y correlación, 23/12](docs/evidencias/logs-y-correlacion-20261223.md): 2 capturas de Grafana
- [Ensayo completo con el stack definitivo, 23/12](docs/evidencias/ensayo-local-completo-20261223.md): levantar desde cero, verificación, las siete fallas con su alerta y su notificación, y el cambio de estrategia de Inventario

## Estado de la entrega

| Entregable | Estado |
|---|---|
| Inventario y Pagos instrumentados | Listos |
| Órdenes instrumentado y generador de tráfico | Listos; ensayados en el clúster el 23/12 |
| Values de Helm de Loki, Alloy, Jaeger, el Collector y Strimzi; configuración del Collector y de Alloy | Listos |
| Values del kube-prometheus-stack | Listos |
| ServiceMonitors | Listos |
| PrometheusRule y Alertmanager | Listos; las cinco alertas dispararon y notificaron en el clúster con un receptor falso de Discord (23/12). Falta el envío a un canal real, con las credenciales del grupo |
| Dashboards en JSON y datasources como código | Listos |
| Diagrama del flujo de señales y catálogo de métricas | Listos |
| Evidencia del diagnóstico guiado | Lista; repetida con el stack definitivo el 23/12 |
| Matriz de decisiones técnicas | Lista |
| Pull Requests y tag `v1.0.0` | PRs en curso; el tag va al final |

## Conclusiones

- **Las tres señales responden preguntas distintas.** En el ensayo, la métrica dijo que Inventario estaba lento, la traza dijo que el tiempo se iba en `inventario.reservar_asiento` y el log de esa traza dijo qué variable lo causaba. Ninguna sola bastaba.
- **El `trace_id` une todo, pero no va en el índice.** Viaja en el `traceparent` y queda en cada log y cada span; como etiqueta de Prometheus o de Loki haría crecer el índice con cada compra.
- **Lo que está en Git se recupera.** Datasources, dashboards, values y reglas son archivos: una fuente de datos borrada vuelve en segundos con `kubectl apply`, y un dashboard hecho a mano no se podría recuperar.
