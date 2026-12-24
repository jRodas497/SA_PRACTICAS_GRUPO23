# Ensayo del diagnóstico guiado, 23 de diciembre de 2026

Salidas de la terminal y capturas de Grafana, en el clúster local `ticketera-p6` levantado desde cero con `scripts/levantar.sh` (9 min 35 s, con la construcción de las imágenes). Horas de Guatemala (UTC−6). Procedimiento: [diagnóstico guiado](../diagnostico-guiado.md).

**Lo que todavía es provisional.** Los values del kube-prometheus-stack, los ServiceMonitors de los servicios, la regla de p95 y el generador de tráfico son del integrante 1 y aún no estaban en `develop`. Para el ensayo se usaron estos reemplazos, fuera del repositorio:

- kube-prometheus-stack 96.9.3 con `-f observabilidad/grafana/values-kube-prometheus-stack.yaml`, retención de 24 h y sin los objetivos del plano de control que kind no expone.
- ServiceMonitors de Inventario (`/actuator/prometheus`) y Pagos (`/metrics`) como dice el contrato, con `honorLabels: true`.
- La regla `TicketeraP95Alto`: `histogram_quantile(0.95, sum by (service, le) (rate(ticketera_request_duration_seconds_bucket[5m]))) > 0.5` durante `2m`. El umbral de 500 ms no es el definitivo.
- `ghz` en un pod del clúster: 1 reserva por segundo a `inventario.ticketera:9090`, recorriendo los asientos de `servicios/inventario/fixtures/asientos.csv`. Órdenes corría con la versión de la práctica 3, sin trazas, así que las trazas empiezan en Inventario.

El mismo día, con lo del integrante 1 ya en `develop`, el ensayo se repitió con las piezas definitivas: [ensayo completo](ensayo-local-completo-20261223.md). Estas capturas quedan como las del primer ensayo.

| Prueba | Resultado |
|---|---|
| Datasources en el clúster (`scripts/datasources.sh estado`) | Los cuatro `OK`, con Jaeger 2.20.0 |
| Línea base de Inventario | p50 de 3,6 ms y p95 de 13,5 ms |
| Latencia de 1,5 s en Inventario | Alerta *Pending* a los 47 s y *Firing* a los 3 min; dashboard, traza y logs de la misma traza la explican |
| Corrección de la latencia | Alerta resuelta 3 min 51 s después |
| Errores al 30 % en Inventario | 29 % de `INTERNAL`; traza en rojo y log `WARN` con la variable |
| Log → traza y traza → logs | Funcionan, después de corregir el salto traza → logs durante el ensayo |
| Borrar un datasource desde la API | `403 Cannot delete read-only data source` |
| Quitar `loki` del ConfigMap, borrar el ConfigMap, cambiar la URL de Loki | Se detecta en Grafana; `scripts/datasources.sh restaurar` lo recupera en 2 a 3 s |

## 1. Latencia en Inventario

### Activar

```text
== 15:31:10 scripts/fallas.sh latencia inventario 1500ms
deployment.apps/inventario env updated
deployment "inventario" successfully rolled out
== 15:31:26 listo
inventario: otlp=http://otel-collector.observability:4317 latencia=1500ms errores=0
```

### La alerta

```text
== 15:32:18 TicketeraP95Alto: inventario pending desde 21:32:13 UTC valor 2.21
== 15:34:19 TicketeraP95Alto: inventario firing desde 21:32:13 UTC valor 2.37
```

![Regla TicketeraP95Alto en Firing, con el p95 de inventario sobre 2 s](diagnostico-guiado-20261223/1-alerta.png)

### El dashboard localiza el servicio

El p95 y el p99 de `inventario ReservarAsiento` pasan de milisegundos a 2,4 s a las 15:32 y vuelven a las 15:44, después de la corrección. La tasa no cambia, salvo las caídas de cada reinicio del pod. El pico de errores de las 15:30 son dos reservas manuales del mismo asiento hechas al probar el tráfico (`FAILED_PRECONDITION`), antes de activar la falla.

![Dashboard de servicios con el p95 de Inventario subiendo y bajando](diagnostico-guiado-20261223/2-dashboard.png)

### La traza muestra el span lento

Traza `ad16d1cdd669e7756dacd0770e7d9238`: 1,51 s, casi todo en `inventario.reservar_asiento`, con el evento `falla.latencia` (`ticketera.falla.latencia_ms = 1500`).

![Traza de 1,51 s con el evento falla.latencia](diagnostico-guiado-20261223/3-traza.png)

### Los logs de esa traza explican la causa

`{namespace="ticketera", app="inventario"} |= "ad16d1cdd669e7756dacd0770e7d9238"` devuelve dos líneas: `INFO Llamada gRPC terminada` con `duracionMs: 1512` y `WARN Latencia controlada de 1500 ms antes de ReservarAsiento (FALLA_LATENCIA=PT1.5S)`.

![Logs de la traza: el WARN dice qué variable provocó la latencia](diagnostico-guiado-20261223/4-logs.png)

Los mismos logs se abren desde el span con *Related logs*:

![Traza y sus logs lado a lado](diagnostico-guiado-20261223/5-traza-a-logs.png)

Y desde el log se vuelve a la traza con *Ver traza en Jaeger*; las únicas etiquetas indexadas son `app`, `level` y `namespace`:

![Detalle del log WARN con el enlace a Jaeger](diagnostico-guiado-20261223/6-log-a-traza.png)

### Corregir y verificar

```text
== 15:43:07 scripts/fallas.sh latencia inventario 0s
deployment "inventario" successfully rolled out
== 15:43:24 listo
== 15:43:24 TicketeraP95Alto: inventario firing valor 2.425
== 15:47:15 TicketeraP95Alto: inactiva (resuelta)
```

![Regla de nuevo en Normal, con el p95 bajando](diagnostico-guiado-20261223/7-recuperado.png)

### El salto traza → logs no funcionaba

Al buscar el botón de logs del span no había ninguno. La configuración pedía la etiqueta `service.name` para armar `{app="..."}`, pero Jaeger entrega el nombre del servicio aparte de las etiquetas:

```text
proceso: {"serviceName":"inventario","tags":["service.instance.id","telemetry.sdk.language","telemetry.sdk.name","telemetry.sdk.version"]}
```

Sin ninguna etiqueta, Grafana no muestra el enlace. `datasources.yaml` pasó a una consulta propia, `{namespace="ticketera"} |= "${__trace.traceId}"`, y desde entonces aparece *Related logs*. La prueba del 21/12 había comprobado la consulta en Loki, pero no el botón.

## 2. Errores en Inventario

```text
== 15:54:37 scripts/fallas.sh errores inventario 0.3
== 15:54:53 listo
== 15:57:23 errores por código en 2 min
{"code":"INTERNAL"} 34.7
{"code":"OK"} 85.3
{"level":"WARN","message":"Error controlado en ReservarAsiento (FALLA_TASA_ERRORES=0.3)","trace_id":"8cc51d6658212101db433f7d9ffd61a5"}
== 15:58:09 scripts/fallas.sh errores inventario 0
inventario: otlp=http://otel-collector.observability:4317 latencia=0s errores=0
```

Jaeger encuentra esas trazas con la etiqueta `error=true`, y sus logs son `WARN Error controlado…` y `ERROR Llamada gRPC terminada`.

![Dashboard con los errores de Inventario sobre el 5 %](diagnostico-guiado-20261223/13-errores-dashboard.png)

![Traza en rojo con INTERNAL: Ocurrió un error interno](diagnostico-guiado-20261223/14-errores-traza.png)

## 3. Fuente de datos borrada

### Desde la interfaz no se puede

```text
== 15:48:27 DELETE /api/datasources/uid/loki   (lo mismo que el botón Delete)
{"message":"Cannot delete read-only data source"} HTTP 403
```

### Quitar Loki del ConfigMap

```text
== 15:48:27 scripts/datasources.sh quitar loki
configmap/grafana-datasources-ticketera replaced
== 15:48:48 scripts/datasources.sh estado
prometheus: existe; prueba: OK Successfully queried the Prometheus API.
loki: NO EXISTE
jaeger: existe; prueba: OK Data source is working
alertmanager: existe; prueba: OK Alertmanager 0.35.1
== 15:51:14 consulta a Loki desde Grafana
{"message":"Data source not found"} HTTP 404
```

En Grafana, los paneles de logs quedan en *No data* con el triángulo rojo, Loki falta en la lista y las trazas pierden *Related logs*:

![Dashboard con los paneles de logs sin datos](diagnostico-guiado-20261223/8-sin-loki-dashboard.png)

![Lista de fuentes de datos sin Loki](diagnostico-guiado-20261223/9-sin-loki-datasources.png)

![Span sin el botón Related logs](diagnostico-guiado-20261223/10-sin-loki-traza.png)

### Recuperar desde Git

```text
== 15:51:14 scripts/datasources.sh restaurar
configmap/grafana-datasources-ticketera configured
Datasources restaurados: prometheus loki jaeger alertmanager
real	0m2,636s
== 15:51:16 scripts/datasources.sh estado
prometheus: existe; prueba: OK Successfully queried the Prometheus API.
loki: existe; prueba: OK Data source successfully connected.
jaeger: existe; prueba: OK Data source is working
alertmanager: existe; prueba: OK Alertmanager 0.35.1
```

![Las cuatro fuentes de datos de nuevo](diagnostico-guiado-20261223/11-restaurado-datasources.png)

![Dashboard con los paneles de logs otra vez con datos](diagnostico-guiado-20261223/12-restaurado-dashboard.png)

### El ConfigMap entero y una URL equivocada

```text
== 15:51:21 scripts/datasources.sh quitar          (borra el ConfigMap)
== 15:51:41 scripts/datasources.sh estado
prometheus: NO EXISTE
loki: NO EXISTE
jaeger: NO EXISTE
alertmanager: NO EXISTE
== 15:51:42 scripts/datasources.sh restaurar
Datasources restaurados: prometheus loki jaeger alertmanager
== 15:51:44 listo

== 15:51:52 URL de Loki cambiada en el ConfigMap (puerto 3199)
== 15:52:12 scripts/datasources.sh estado
loki: existe; prueba: ERROR error from loki: Get "http://loki.observability.svc.cluster.local:3199/...": dial tcp 10.96.237.89:3199: i/o timeout
== 15:52:52 scripts/datasources.sh restaurar
Datasources restaurados: prometheus loki jaeger alertmanager
loki: existe; prueba: OK Data source successfully connected.
```

## 4. Limitaciones

- La alerta es la regla provisional; la de errores y la de reinicios, y el envío de Alertmanager al canal del grupo, no se ensayaron aquí.
- Las trazas empiezan en Inventario porque el tráfico no pasaba por Órdenes. La traza completa de una compra (Órdenes → Inventario y Órdenes → Kafka → Pagos) queda para el ensayo integrado.
