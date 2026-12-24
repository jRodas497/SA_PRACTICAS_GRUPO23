# Inventario, logs y Grafana

Parte del integrante 2 en la práctica 6 (tareas T07 a T12): Inventario instrumentado, Loki y Alloy, datasources con correlación, dashboards, el diagnóstico guiado y el diagrama del flujo de señales.

## Índice

1. [Introducción](#1-introducción)
2. [Inventario: las tres señales](#2-inventario-las-tres-señales)
3. [Logs: del stdout a Loki](#3-logs-del-stdout-a-loki)
4. [Consultas LogQL](#4-consultas-logql)
5. [Cardinalidad](#5-cardinalidad)
6. [Correlación entre logs y trazas](#6-correlación-entre-logs-y-trazas)
7. [Grafana como código](#7-grafana-como-código)
8. [Pruebas y evidencia](#8-pruebas-y-evidencia)
9. [Decisiones técnicas](#9-decisiones-técnicas)
10. [Estado y limitaciones](#10-estado-y-limitaciones)
11. [Conclusiones](#11-conclusiones)

## 1. Introducción

Una métrica dice que algo anda mal, una traza dice dónde y un log dice por qué. Para que eso sirva en un diagnóstico hay que poder pasar de una señal a otra sin copiar ids a mano, y hay que poder buscar en los logs sin que el índice crezca con cada compra.

Este documento explica cómo emite Inventario sus tres señales, cómo llegan los logs a Loki, qué consultas sirven para diagnosticar, cuánto crece cada índice y cómo salta Grafana de un log a su traza y de vuelta, todo cargado desde Git.

![Flujo de señales](diagramas/flujo-senales.png)

Fuente editable: [diagramas/flujo-senales.drawio](diagramas/flujo-senales.drawio). Configuración y comandos: [observabilidad/README.md](../observabilidad/README.md). Nombres y puertos: [contrato de integración](contrato-integracion.md).

## 2. Inventario: las tres señales

Inventario es el servicio de la fase 2, con la misma lógica de negocio. Lo que se agregó está en su [README](../servicios/inventario/README.md).

| Señal | Qué sale | Adónde |
|---|---|---|
| Métricas | `ticketera_requests_total` y `ticketera_request_duration_seconds` por `method` y `code`; `ticketera_reservations_total` por resultado; asientos por evento | `:8081/actuator/prometheus`, que Prometheus lee |
| Logs | Una línea JSON por evento con `level`, `service`, `message`, `trace_id` y `span_id` | stdout, que Alloy lee |
| Trazas | Un span `SERVER` por llamada gRPC y el span manual `inventario.reservar_asiento` | OTLP/gRPC al Collector |

Lo que une las tres señales:

- El interceptor de gRPC **extrae el contexto W3C de la metadata**. La reserva continúa la traza de Órdenes con el mismo `trace_id`, en vez de empezar otra.
- Los logs toman el `trace_id` y el `span_id` del span activo, así que cada log apunta a su tramo.
- Las fallas controladas (`FALLA_LATENCIA`, `FALLA_TASA_ERRORES`) ocurren dentro de `inventario.reservar_asiento` y escriben un log `WARN` con el nombre de la variable: ese log es la explicación de la falla.

## 3. Logs: del stdout a Loki

Los servicios no conocen a Loki: escriben en stdout. Alloy corre como DaemonSet y hace el resto ([`config.alloy`](../observabilidad/alloy/config.alloy)):

1. Descubre los pods de su nodo en `ticketera`, `kafka` y `observability`.
2. Les pone `namespace` y `app`, que sale de la etiqueta `app.kubernetes.io/name` del pod.
3. Lee el log de cada contenedor por la API de Kubernetes.
4. Saca `level` del JSON y lo pasa a mayúsculas: `info` queda `INFO` y `warning` queda `WARN`, así Java, Go y las bibliotecas usan los mismos valores.
5. Descarta cualquier otra etiqueta y manda la línea a Loki.

Loki corre monolítico (*single binary*), guarda en disco y borra lo que tiene más de 72 h. Indexa solo las etiquetas: el contenido de la línea se recorre al consultar. Por eso los filtros de texto (`|=`) son la forma barata de buscar un id.

Una línea que no es JSON llega igual, pero sin `level`. Pasa con la primera línea de la JVM, con Órdenes mientras use el formato de texto de la práctica 3 y con PostgreSQL, Redis y Apicurio.

## 4. Consultas LogQL

Todas se probaron contra el Loki del clúster el 23/12; la columna de la derecha es lo que devolvieron en las últimas 24 h.

| Para qué | Consulta | Resultado |
|---|---|---|
| Los logs de una compra, de todos los servicios | `{namespace="ticketera"} \|= "<trace_id>"` | Las líneas de esa traza. Es la que arma el botón *Related logs* |
| Lo mismo, comparando el campo exacto | `{namespace="ticketera"} \| json \| trace_id="<trace_id>"` | Igual, pero parsea cada línea: más lenta |
| La causa de una falla provocada | `{namespace="ticketera", level="WARN"} \|= "FALLA_"` | 752 líneas del ensayo, cada una con la variable y su valor |
| Errores de un servicio | `{namespace="ticketera", app="inventario", level="ERROR"}` | 57 líneas |
| Llamadas lentas de Inventario | `{namespace="ticketera", app="inventario"} \|= "Llamada gRPC terminada" \| json \| duracionMs > 1000` | 693 llamadas de la falla de latencia |
| Llamadas que no terminaron en `OK` | `{namespace="ticketera", app="inventario"} \|= "Llamada gRPC terminada" \| json \| resultado != "OK"` | 61 |
| Una línea corta por llamada | `{namespace="ticketera", app="inventario"} \| json \| line_format "{{.level}} {{.resultado}} {{.duracionMs}} ms {{.message}}"` | `INFO FAILED_PRECONDITION 1 ms Llamada gRPC terminada` |
| Trazas que no se pudieron exportar | `{namespace="ticketera", level="ERROR"} \|~ "(?i)export"` | Vacía sin fallas; con el endpoint roto, `Failed to export 2 spans` |
| Logs del Collector | `{namespace="observability", app="opentelemetry-collector"}` | 13 líneas |
| Volumen por servicio y nivel (panel del dashboard) | `sum by (app, level) (count_over_time({namespace="ticketera"}[5m]))` | Una serie por stream |

El orden importa: primero el selector de etiquetas, que usa el índice; después los filtros de texto, que descartan líneas sin parsearlas; al final `json` y los filtros por campo.

## 5. Cardinalidad

La **cardinalidad** es cuántas combinaciones distintas de etiquetas hay. En Loki cada combinación es un *stream*; en Prometheus, una serie. Las dos herramientas guardan un índice por combinación, así que el costo crece con ellas y no con el volumen de datos.

**En Loki.** Las únicas etiquetas son `namespace`, `app` y `level`: hoy hay 28 streams, 9 de ellos en `ticketera`. El `trace_id` va dentro de la línea. En una hora los logs de `ticketera` llevaron 389 `trace_id` distintos; como etiqueta habrían abierto más de 389 streams por hora, cada uno con su propio índice y sus propios fragmentos pequeños, y sin techo, porque cada compra trae uno nuevo. Lo mismo pasaría con `ordenId`, `pagoId` o el comprador.

**En Prometheus.** Las series `ticketera_*` son 145 de 50 814. Cada combinación de `service`, `method` y `code` del histograma cuesta 14 series: 12 buckets, `_count` y `_sum` (15 en Inventario, que agrega `_max`). Con el id del comprador como etiqueta, cada comprador multiplicaría esas 14 series: 10 000 compradores serían 140 000 series por método y código.

**La excepción acotada.** Los gauges de asientos llevan `evento_id`: una serie por evento, 4 en total. Se aceptó porque los eventos son pocos y los crea el equipo, no los usuarios. Si el catálogo de eventos creciera sin límite, ese dato tendría que salir de la etiqueta, como el comprador.

Respuesta a la pregunta de la matriz de decisiones: el id del usuario no es una etiqueta de Prometheus porque cada valor nuevo crea series nuevas que ocupan memoria para siempre, mientras que una consulta casi nunca necesita agrupar por usuario. Cuando hace falta seguir a un usuario o a una compra, el id está en los logs y en los atributos del span. Detalle y salidas: [evidencia, secciones 4 a 6](evidencias/logs-y-correlacion-20261223.md#4-etiquetas-y-streams-de-loki).

## 6. Correlación entre logs y trazas

Las dos direcciones están en [`datasources.yaml`](../observabilidad/grafana/datasources.yaml), no en la interfaz.

| Salto | Cómo funciona |
|---|---|
| Log → traza | Campo derivado del datasource `loki`: la expresión `"trace_id":\s*"([0-9a-f]{32})"` saca el id de la línea y lo vuelve un enlace **Ver traza en Jaeger** hacia el datasource `jaeger` |
| Traza → logs | Botón **Related logs** de cada span: abre `{namespace="ticketera"} \|= "<trace_id>"` en `loki`, de 5 min antes a 5 min después del span |

El salto traza → logs busca por namespace y no por servicio. La opción estándar arma `{app="<servicio>"}` a partir de la etiqueta `service.name` del span, pero Jaeger guarda el nombre del servicio aparte de las etiquetas; Grafana no la encuentra y, sin ninguna etiqueta, no muestra el botón. Se encontró en el ensayo del 23/12. Buscar en todo el namespace, además, trae los logs de todos los servicios de la compra.

Probado de ida y vuelta con trazas reales de Inventario ([capturas 5 y 6 del diagnóstico guiado](evidencias/diagnostico-guiado-20261223.md#los-logs-de-esa-traza-explican-la-causa)) y de Pagos ([evidencia, sección 3](evidencias/logs-y-correlacion-20261223.md#3-correlación-en-grafana-con-pagos)).

Un enlace de log que lleva a una traza vacía también es una pista: con el endpoint OTLP de Inventario roto, la reserva funcionó y su log tenía `trace_id`, pero Jaeger no tenía la traza, y Loki mostraba `Failed to export 2 spans`.

## 7. Grafana como código

Grafana es el del kube-prometheus-stack. Sus datasources y dashboards son ConfigMaps en [`observabilidad/grafana/`](../observabilidad/grafana/) que cargan los sidecars del chart; `kubectl apply -k observabilidad/grafana` los aplica.

| Datasource (UID) | Para qué |
|---|---|
| `prometheus` | Paneles RED, de negocio, de Kubernetes y de salud de las trazas |
| `loki` | Paneles de logs y Explore; log → traza |
| `jaeger` | Trazas; traza → logs |
| `alertmanager` | Alertas activas, grupos y silencios |

| Dashboard (UID) | Paneles | Variables |
|---|---|---|
| `ticketera-servicios` | Peticiones por segundo, errores (%) con el umbral de 5 %, p50/p95/p99 por método, respuestas por código, logs por nivel, advertencias y errores, salud de las trazas | `service`, `method` |
| `ticketera-kubernetes` | CPU y memoria por pod con su límite, reinicios, pods listos, último OOMKilled | `namespace`, `service` |
| `ticketera-negocio` | Órdenes por minuto, pagos aprobados y rechazados, lag de Pagos, reservas por resultado, asientos por evento | |

Los JSON se generan con [`generar-dashboards.py`](../observabilidad/grafana/generar-dashboards.py): un cambio de consulta se hace ahí, una sola vez. Lo provisionado es de solo lectura: Grafana responde `403` si se intenta borrar desde la interfaz o la API, y lo que se pierde se recupera desde Git con [`scripts/datasources.sh restaurar`](../scripts/datasources.sh). Cómo reconocerlo y corregirlo: [diagnóstico guiado](diagnostico-guiado.md#4-fuente-de-datos-borrada).

## 8. Pruebas y evidencia

| Fecha | Qué se probó | Resultado y detalle |
|---|---|---|
| 21/12 | Loki y Alloy con logs sintéticos; datasources y dashboards en un clúster desechable | Etiquetas `app`, `level` y `namespace`; filtro por traza correcto. [observabilidad/README.md](../observabilidad/README.md#pruebas) |
| 23/12 | Inventario: compilación y pruebas por commit | 32 + 385 pruebas, sin fallas |
| 23/12 | Las 26 consultas PromQL de los dashboards contra Inventario en Docker | Todas válidas. [observabilidad/README.md](../observabilidad/README.md#pruebas) |
| 23/12 | Diagnóstico guiado en el clúster: latencia, errores y datasource borrado | Alerta, dashboard, traza y logs de la misma traza; recuperación desde Git en 2 a 3 s. [Evidencia con 14 capturas](evidencias/diagnostico-guiado-20261223.md) |
| 23/12 | Cardinalidad, LogQL, correlación con Pagos y endpoint OTLP de Inventario | [Evidencia con 2 capturas](evidencias/logs-y-correlacion-20261223.md) |

## 9. Decisiones técnicas

| Decisión | Por qué | Alternativa descartada |
|---|---|---|
| Alloy para los logs y el Collector solo para las trazas | Cada falla queda aislada: un Collector caído no deja sin logs, que es lo que explica la falla | Logs también por el Collector, con un solo agente para todo |
| Alloy lee por la API de Kubernetes | No necesita montar directorios del nodo; en un clúster de un nodo la carga extra sobre la API no importa | Leer `/var/log/pods` con un `hostPath` |
| Solo `namespace`, `app` y `level` como etiquetas | Pocos streams estables; los ids se filtran con `\|=` o `json` | `trace_id`, `service` o el comprador como etiqueta |
| `level` en mayúsculas | Java escribe `WARN`, Go y otras bibliotecas `warning`: una sola consulta sirve para todos | Dejar cada uno como viene |
| Loki monolítico en disco, 72 h | Cabe en una computadora. La retención es corta, como pide el enunciado, pero no de 24 h: los logs de un ensayo siguen ahí cuando se revisa días después | Modo distribuido con almacenamiento de objetos |
| Traza → logs con consulta propia por namespace | Funciona con Jaeger y trae los logs de todos los servicios de la compra | Mapear `service.name` a `app`: Grafana no muestra el botón |
| Datasources y dashboards como ConfigMaps | Sobreviven a un reinicio de Grafana, no se pueden cambiar por error desde la interfaz y se recuperan con `kubectl apply` | Crearlos a mano o por la API: viven en la base de Grafana y el rubro de dashboards valdría cero |
| Dashboards generados por un script | Las 26 consultas siguen el mismo patrón y se revisan como código | Editar el JSON exportado a mano |
| Jaeger fijo en 2.20.0 | Desde la 2.21 no atiende `/api/services` y el datasource de Grafana falla | La última versión |

## 10. Estado y limitaciones

- **Falta la compra completa.** Órdenes todavía corre la versión de la práctica 3, sin trazas y con logs de texto. Inventario y Pagos están probados por separado, con un `traceparent` propio y con el emisor sintético.
- **El stack de métricas fue provisional.** Los values del kube-prometheus-stack, los ServiceMonitors de los servicios, la regla de p95 y el tráfico del ensayo los reemplaza el integrante 1; con los suyos se repiten el diagnóstico y sus capturas.
- **Inventario no cuenta sus exportaciones fallidas.** Pagos publica `ticketera_trace_exports_total`; en Inventario esa falla se ve en los logs `ERROR` de `GrpcExporter`.
- Loki guarda en el disco del nodo: si se borra el clúster, los logs se pierden.

## 11. Conclusiones

- **Los ids van en la línea, no en el índice.** Con tres etiquetas, Loki tiene 28 streams; con el `trace_id` como etiqueta tendría cientos por hora. El filtro `|= "<trace_id>"` encuentra la compra igual.
- **La correlación se prueba con datos reales.** La configuración del salto traza → logs se veía correcta y aun así el botón no aparecía; solo se notó al abrir una traza real.
- **Lo que está en Git se recupera en segundos.** Un datasource borrado vuelve con `kubectl apply`, sin tocar la base de Grafana ni reiniciarlo.
