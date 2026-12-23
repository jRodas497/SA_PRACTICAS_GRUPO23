# Diagnóstico guiado: falla escondida en Inventario y fuente de datos borrada

Parte del integrante 2 en la práctica 6 (tarea T11). Cómo encontrar con Grafana, explicar y corregir dos fallas del troubleshooting en vivo: la latencia o los errores escondidos en Inventario, que es también el diagnóstico guiado del enunciado, y una fuente de datos de Grafana borrada. El Collector detenido y el endpoint OTLP equivocado están en [trazas e infraestructura](trazas-e-infraestructura.md#7-fallas-y-recuperación).

Ensayo con horas, salidas y capturas: [evidencia del 23/12](evidencias/diagnostico-guiado-20261223.md).

## Índice

1. [Por dónde empezar](#1-por-dónde-empezar)
2. [Latencia en Inventario](#2-latencia-en-inventario)
3. [Errores en Inventario](#3-errores-en-inventario)
4. [Fuente de datos borrada](#4-fuente-de-datos-borrada)
5. [Para la defensa](#5-para-la-defensa)

## 1. Por dónde empezar

Todo el diagnóstico se hace en Grafana, en este orden:

1. **Alerting → Alert rules**, filtro *Firing*: qué regla se disparó y para qué servicio. Su anotación `dashboard` lleva al tablero de ese servicio.
2. **Dashboard Ticketera · Servicios (RED)** con la variable *Servicio*: peticiones, errores (%), p50/p95/p99 por método, respuestas por código, logs por nivel, advertencias y errores, y la salud de las trazas.
3. **Explore → Jaeger → Search**: trazas del servicio, con *Min duration* si el problema es latencia o con la etiqueta `error=true` si son errores. En la traza, el span que se lleva el tiempo o el que tiene el error.
4. **Botón *Related logs* del span**: los logs de toda la traza (`{namespace="ticketera"} |= "<trace_id>"`). Desde un log, el botón *Ver traza en Jaeger* hace el camino inverso.
5. **Connections → Data sources**, si un panel dice *No data* con un triángulo rojo: comprobar que su fuente de datos sigue ahí.

| Lo que se ve | Primera sospecha | Dónde se confirma |
|---|---|---|
| p95 alto en un servicio, con errores y tasa normales | Latencia: falla controlada, base de datos | La traza: qué span se lleva el tiempo; los logs `WARN` de esa traza |
| Errores (%) sobre la línea del 5 % | Falla controlada de errores o una dependencia caída | Respuestas por código; trazas en rojo; logs `WARN`/`ERROR` |
| Paneles de logs sin datos y con triángulo rojo, métricas bien | Datasource `loki` borrado o mal configurado | Connections → Data sources; botón *Test* |
| Todos los paneles sin datos | Datasource `prometheus` borrado, o el ConfigMap entero | Connections → Data sources |
| Trazas sin *Related logs* | Datasource `loki` borrado | Connections → Data sources |
| Un servicio sin series RED y los demás bien | ServiceMonitor | `up` del servicio en Explore |
| Ninguna traza nueva, panel *Collector* en 0 | Collector detenido | [Trazas e infraestructura](trazas-e-infraestructura.md#collector-detenido) |
| Falta el tramo de un servicio en la traza | Endpoint OTLP del servicio | [Trazas e infraestructura](trazas-e-infraestructura.md#endpoint-otlp-equivocado-en-un-servicio) |

## 2. Latencia en Inventario

Se provoca con `scripts/fallas.sh latencia inventario 1500ms` (la variable `FALLA_LATENCIA` del Deployment). Inventario espera ese tiempo dentro del span `inventario.reservar_asiento`, antes de reservar.

| Paso | Qué se ve |
|---|---|
| Síntoma | La alerta de p95 pasa a *Firing* con `service="inventario"`. En el dashboard, el p95 de `inventario ReservarAsiento` sube de unos 15 ms a más de 2 s; la tasa y los errores no cambian, y los otros servicios tampoco |
| Confirmar | Jaeger, *Service* `inventario`, *Min duration* `1s`: la traza dura 1,5 s y casi todo es el span `inventario.reservar_asiento`, que tiene el evento `falla.latencia` con `ticketera.falla.latencia_ms = 1500` y la variable `FALLA_LATENCIA` |
| Explicar | *Related logs* del span: `WARN Latencia controlada de 1500 ms antes de ReservarAsiento (FALLA_LATENCIA=PT1.5S)`, con el mismo `trace_id`. El `INFO Llamada gRPC terminada` de esa traza marca `duracionMs: 1512`. El panel *Advertencias y errores* del dashboard muestra el mismo `WARN` |
| Corregir | `scripts/fallas.sh latencia inventario 0s`: la variable vuelve a 0 y el pod se reinicia |
| Verificar | Las trazas nuevas vuelven a durar milisegundos. El p95 baja cuando las peticiones lentas salen de la ventana de 5 minutos, y la alerta se resuelve (en el ensayo, a los 4 minutos) |

Consultas para escribirlas a mano en Explore:

```promql
histogram_quantile(0.95, sum by (service, method, le) (rate(ticketera_request_duration_seconds_bucket{service="inventario"}[5m])))
```

```logql
{namespace="ticketera", app="inventario", level="WARN"} | json | falla="latencia"
{namespace="ticketera"} |= "<trace_id>"
```

## 3. Errores en Inventario

Se provoca con `scripts/fallas.sh errores inventario 0.3` (`FALLA_TASA_ERRORES`, de 0 a 1). Con esa probabilidad, `ReservarAsiento` responde `INTERNAL` con la razón `FALLA_CONTROLADA`.

| Paso | Qué se ve |
|---|---|
| Síntoma | Errores (%) de `inventario` cerca del 30 %, sobre la línea del 5 %; en *Respuestas por código* aparece `INTERNAL`. La alerta de errores (más de 5 % durante 5 minutos) se dispara cuando se cumple ese plazo |
| Confirmar | Jaeger, *Service* `inventario`, *Tags* `error=true`: la traza sale en rojo con `INTERNAL: Ocurrió un error interno`, y el span `inventario.reservar_asiento` tiene el evento `falla.error` con la variable |
| Explicar | *Related logs*: `WARN Error controlado en ReservarAsiento (FALLA_TASA_ERRORES=0.3)` y `ERROR Llamada gRPC terminada` del interceptor, con el mismo `trace_id` |
| Corregir | `scripts/fallas.sh errores inventario 0` |
| Verificar | `INTERNAL` desaparece de *Respuestas por código* y Errores (%) vuelve a 0 |

`FAILED_PRECONDITION` (asiento ocupado) también cuenta como error según el contrato. Si sube ese código y no `INTERNAL`, no es una falla de Inventario: alguien está pidiendo asientos ya reservados, y el panel *Reservas por resultado* del dashboard de negocio lo muestra como `unavailable`.

## 4. Fuente de datos borrada

Los cuatro datasources (`prometheus`, `loki`, `jaeger` y `alertmanager`) están en [`observabilidad/grafana/datasources.yaml`](../observabilidad/grafana/datasources.yaml), que el sidecar de Grafana carga desde un ConfigMap. Por eso:

- Desde la interfaz o la API no se pueden borrar ni editar: Grafana responde `403 Cannot delete read-only data source`.
- Desaparecen si alguien quita su entrada del ConfigMap (el archivo tiene `prune: true`) o borra el ConfigMap; el sidecar recarga Grafana en segundos.
- Reiniciar Grafana no los recupera si el ConfigMap ya no los tiene.

| Paso | Qué se ve |
|---|---|
| Síntoma | Los paneles que usan esa fuente quedan en *No data* con un triángulo rojo, cuyo mensaje dice que el datasource no existe. Si falta `loki`, las trazas pierden el botón *Related logs*; si falta `prometheus`, quedan así todos los paneles de métricas |
| Confirmar | *Connections → Data sources*: falta la fuente. Si está pero su URL cambió, el botón *Test* falla (en el ensayo, `i/o timeout`) |
| Explicar | La fuente se define como código y alguien la quitó o la cambió en el ConfigMap; Grafana no guarda una copia propia |
| Corregir | `scripts/datasources.sh restaurar`, que hace `kubectl apply` de `datasources.yaml` y espera a que vuelvan las cuatro, con el mismo UID. Equivale a `kubectl apply -k observabilidad/grafana`, que además repone los dashboards |
| Verificar | `scripts/datasources.sh estado`: las cuatro existen y pasan la prueba de conexión. Los paneles vuelven a mostrar datos: buscan el datasource por UID, así que los dashboards no se tocan |

Para ensayarlo: `scripts/datasources.sh quitar loki` quita una entrada y `scripts/datasources.sh quitar` borra el ConfigMap entero.

## 5. Para la defensa

- **Por qué el p95 marca 2,4 s si la latencia es de 1,5 s.** `histogram_quantile` no conoce cada duración, solo cuántas cayeron en cada bucket (`0.005 … 1, 2.5, 5, 10`). Las peticiones de 1,5 s caen entre 1 y 2,5 s, y la función interpola dentro de ese intervalo. Sirve para ver que algo cambió y para disparar la alerta; la duración exacta está en la traza.
- **Por qué la alerta tarda.** La regla usa `rate(...[5m])` y `for: 2m`: con 1 reserva por segundo, el p95 supera el umbral en menos de un minuto, queda *Pending* 2 minutos y pasa a *Firing*. Al corregir pasa lo inverso: la alerta se resuelve cuando las peticiones lentas salen de la ventana.
- **Por qué los ids van en los logs y no en las etiquetas.** Un `trace_id` como etiqueta de Loki o de Prometheus crearía una serie por petición. Se filtran con `|=` o `| json` sobre el cuerpo del log.
- **Por qué el salto traza → logs busca por `trace_id` y no por servicio.** Jaeger guarda el nombre del servicio aparte de las etiquetas del span, así que Grafana no encuentra `service.name` para armar `{app="..."}`. Buscar el `trace_id` en todo el namespace trae además los logs de los otros servicios de la misma compra.
- **Por qué la fuente de datos vuelve con un `kubectl apply`.** Está declarada en Git y la carga un sidecar; el UID fijo hace que los dashboards y los saltos entre señales la encuentren otra vez sin tocarlos.
