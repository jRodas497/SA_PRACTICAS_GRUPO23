# Ensayo completo con el stack definitivo, 23 de diciembre de 2026

Con todo lo de los tres integrantes ya en `develop` (5597563), se borró el clúster local y se levantó desde cero, como en un equipo nuevo. Después se corrió cada falla con tráfico y se esperó la alerta, la notificación y la recuperación. Horas de Guatemala (UTC−6); las notificaciones muestran la hora en UTC.

Este ensayo reemplaza las piezas provisionales del [primer ensayo del diagnóstico](diagnostico-guiado-20261223.md).

| Prueba | Resultado |
|---|---|
| Pruebas sin clúster | Órdenes 27, Inventario 417 y Pagos 12 paquetes, sin fallas; reglas con promtool; Alertmanager con amtool para los cuatro canales; script de k6 |
| `scripts/levantar.sh` desde cero | Terminó bien en 10 min 23 s, con las imágenes de los servicios en caché |
| `scripts/verificar.sh` con tráfico | `Todo bien`: 7 targets, 5 reglas, ruta a Discord, métricas de los tres servicios, lag 0 y 120 órdenes y 120 pagos en 2 minutos |
| Trazas | 37 de 38 compras con Órdenes, Inventario y Pagos en una sola traza; la que faltaba era la más reciente, todavía sin exportar |
| Loki | Solo `app`, `level` y `namespace`; 31 streams |
| Siete fallas | Las cinco alertas dispararon y llegaron al receptor con el enlace al dashboard, y cada corrección las resolvió. Con la ruta rota, la alerta no llegó hasta corregir la ruta. El datasource quitado y el endpoint OTLP equivocado se vieron y se corrigieron con su script |
| Hallazgo | Con `Recreate`, cada reinicio de Inventario hacía fallar unas 30 compras. Se cambió a `RollingUpdate` con `preStop` y quedó en 0 |

## 1. Entorno

| | |
|---|---|
| Equipo | Fedora 44, 12 CPU x86_64, 14 GiB de RAM |
| Herramientas | Docker 29.10.1 con buildx 0.39.1, kind 0.33.0, kubectl 1.35.11, Helm 4.3.3, curl, jq |
| `practica6/.env` | `GRAFANA_ADMIN_PASSWORD` y `CANAL_ALERTAS=discord` |
| Canal | `DISCORD_WEBHOOK_URL` apunta a un receptor falso dentro del clúster: un servidor HTTP de 25 líneas en Python que imprime cada POST y responde 204. Prueba la ruta, la plantilla y el enlace sin publicar en un canal real |

## 2. Pruebas sin clúster

```text
servicios/ordenes     ./mvnw -B test     27 pruebas, 0 fallas (15 s)
servicios/inventario  ./mvnw -B test     417 pruebas, 0 fallas (3 min 11 s)
servicios/pagos       go test ./...      12 paquetes ok (13 s)

promtool test rules reglas-test.yaml     SUCCESS
promtool check rules reglas.yaml         SUCCESS: 7 rules found
amtool check-config (discord, telegram, correo, sin canal)   SUCCESS en los cuatro
k6 inspect compras.js                    escenario compras, constant-arrival-rate
```

Los comandos de promtool, amtool y k6 son los de [métricas y alertas, sección 8](../metricas-y-alertas.md#8-validación-sin-clúster).

## 3. Levantar desde cero

```text
$ kind delete cluster --name ticketera-p6
$ time scripts/levantar.sh
...
deployment "ordenes" successfully rolled out
real    10m23,496s
```

Las imágenes de los servicios salieron de la caché de Docker en 26 s; sin caché tardan unos 6 minutos (sección 8). Las de Strimzi, Kafka, Prometheus, Grafana, Loki, Jaeger y las demás se descargaron dentro del nodo nuevo. Con todo instalado y el tráfico corriendo, el nodo usó **4,5 GB de RAM** y 6,7 GB de disco en imágenes.

```text
$ scripts/probar-traza.sh
Correcto: una sola traza con emisor-sintetico pagos

$ scripts/datasources.sh estado
prometheus: existe; prueba: OK Successfully queried the Prometheus API.
loki: existe; prueba: OK Data source successfully connected.
jaeger: existe; prueba: OK Data source is working
alertmanager: existe; prueba: OK Alertmanager 0.35.1
```

## 4. Verificación con tráfico

`scripts/generar-trafico.sh iniciar` y, 3 minutos después, `scripts/verificar.sh`:

```text
== Targets
  OK     target ordenes arriba
  OK     target inventario arriba
  OK     target pagos arriba
  OK     target otel-collector arriba
  OK     target jaeger arriba
  OK     target ticketera-kafka-exporter arriba
  OK     target kube-state-metrics arriba
== Reglas
  OK     regla TicketeraErroresAltos cargada
  OK     regla TicketeraP95Alto cargada
  OK     regla TicketeraPodReiniciandose cargada
  OK     regla TicketeraServicioSinMetricas cargada
  OK     regla TicketeraCollectorCaido cargada
  OK     ninguna alerta de la ticketera activa
== Alertmanager
  OK     la ruta de la ticketera va a discord
  OK     plantilla con la URL de Grafana: http://localhost:3000
  OK     Prometheus envía a 1 Alertmanager
== Métricas de los servicios
  OK     ordenes publica ticketera_requests_total (188 llamadas)
  OK     inventario publica ticketera_requests_total (178 llamadas)
  OK     pagos publica ticketera_requests_total (187 llamadas)
  OK     p95 de Órdenes en 5 min: 0.02492662663891048s (el umbral de la alerta es 0.5 s)
  OK     sin errores en los últimos 5 minutos
== Kafka y órdenes
  OK     lag de Pagos en ordenes.creadas: 0
  OK     órdenes creadas en los últimos 2 min: 120
  OK     pagos aprobados en los últimos 2 min: 120

Todo bien
```

Una compra real cruza los tres servicios en una sola traza:

```text
ordenes  ticketera.v1.OrdenesService/CrearOrden        16 ms
ordenes  ordenes.crear_orden                           14 ms
ordenes  ticketera.v1.InventarioService/ReservarAsiento 6 ms
ordenes  send ordenes.creadas                           7 ms
pagos    process ordenes.creadas                        8 ms
pagos    cobrar orden                                   2 ms
pagos    send pagos.procesados                          1 ms
```

En esta traza, la más reciente, todavía no había llegado el tramo del servidor de Inventario: el Collector exporta por lotes cada pocos segundos. De las 38 trazas de los 5 minutos anteriores, 37 tenían `inventario`, `ordenes` y `pagos`.

En Loki, Órdenes escribe JSON con `trace_id` (99 líneas en 5 minutos) y las etiquetas siguen siendo solo `app`, `level` y `namespace`.

## 5. Las fallas

Cada falla se provocó, se esperó la alerta en Prometheus y la notificación en el receptor, y se corrigió con el comando documentado. La columna "Alerta" cuenta desde que se provocó la falla.

| Falla | Alerta | Notificación | Corrección | Resuelta |
|---|---|---|---|---|
| Latencia de 1,5 s en Inventario | `TicketeraP95Alto` a los 2 min 56 s | 23 s después | `fallas.sh latencia inventario 0s` | 4 min 55 s después, con aviso `RESUELTA` |
| 30 % de errores en Órdenes | `TicketeraErroresAltos` a los 5 min 56 s | 28 s después | `fallas.sh errores ordenes 0` | 4 min 36 s después, con aviso `RESUELTA` |
| Selector del ServiceMonitor de Pagos cambiado | `TicketeraServicioSinMetricas` a los 2 min 40 s | 22 s después | Volver a aplicar `observabilidad/prometheus/servicemonitors.yaml` | 1 min 11 s después; target de vuelta |
| Collector en 0 réplicas | `TicketeraCollectorCaido` a los 2 min 41 s | 20 s después | `fallas.sh collector-restaurar` | 21 s después |
| Ruta de Alertmanager rota | `TicketeraPodReiniciandose` en *firing*, enviada al receptor `nulo` | Ninguna en 1 min 45 s | `scripts/instalar-metricas.sh` (17 s) | La notificación llegó al terminar el script |
| Datasource `prometheus` quitado | `datasources.sh estado`: `prometheus: NO EXISTE` | — | `datasources.sh restaurar` | Los cuatro `OK` |
| Endpoint OTLP equivocado en Órdenes | 35 trazas solo con Inventario y Pagos; log `ERROR Failed to export 60 spans` | — | `fallas.sh otlp-restaurar ordenes` | Las 25 trazas siguientes, con los tres servicios |

### Latencia en Inventario

```text
[20:36:22] falla: latencia de 1500ms en Inventario
[20:39:18] alerta TicketeraP95Alto(inventario): firing
[20:39:18] p95 de inventario: 2.3532130146082335 s
[20:39:18] p95 de ordenes:    2.3524045194313197 s
[20:39:48] notificación recibida:
  recibida: 2026-12-24T02:39:41+00:00
  título:   [ACTIVA: 1] TicketeraP95Alto en inventario
  mensaje:
    Activa: Latencia p95 alta en inventario
    El p95 de inventario es 2.347s y el umbral es 500 ms durante 2 minutos.
    Dashboard: http://localhost:3000/d/ticketera-servicios?var-service=inventario
    Desde: 2026-12-24 02:39:11 UTC
[20:39:48] corrección: latencia en 0s
[20:44:43] alerta TicketeraP95Alto(inventario): resuelta
[20:44:43] notificación recibida:
  título:   [RESUELTA] TicketeraP95Alto en inventario
[20:44:46] errores de Órdenes durante el ensayo de latencia (501 s): ninguno
```

El p95 marca 2,35 s y no 1,5 s porque `histogram_quantile` interpola dentro del bucket de 1 a 2,5 s. Para la alerta basta que pase de 0,5 s. Órdenes sube igual porque espera a Inventario, como dice [métricas y alertas, sección 7](../metricas-y-alertas.md#7-cómo-disparar-cada-alerta).

El aviso `RESUELTA` repite el último valor de cuando estaba activa ("es 1.883s"), porque Alertmanager reenvía las anotaciones que tenía la alerta.

### Errores en Órdenes

```text
[20:44:46] TicketeraErroresAltos antes del ensayo de errores: ''
[20:44:47] falla: 30 % de errores en Órdenes
[20:50:43] alerta TicketeraErroresAltos(ordenes): firing
[20:50:43] fracción de errores de ordenes: 0.256140350877193
[20:51:13] notificación recibida:
  recibida: 2026-12-24T02:51:11+00:00
  título:   [ACTIVA: 1] TicketeraErroresAltos en ordenes
  mensaje:
    Activa: Errores altos en ordenes
    25.61% de las llamadas de ordenes terminan con un código distinto de OK (umbral: 5 % durante 5 minutos).
    Dashboard: http://localhost:3000/d/ticketera-servicios?var-service=ordenes
    Desde: 2026-12-24 02:50:41 UTC
[20:51:13] corrección: errores en 0
[20:55:49] alerta TicketeraErroresAltos(ordenes): resuelta
```

La alerta tarda casi 6 minutos: unos segundos hasta que la fracción de los últimos 5 minutos pasa del 5 %, y después los 5 minutos del `for` de la regla. Con 30 % inyectado se ve 25,6 % porque la ventana todavía mezcla llamadas de antes de la falla. El log `WARN` de cada error dice la causa: `Error controlado en CrearOrden (FALLA_TASA_ERRORES=0.3)`, con su `trace_id` (captura 2).

### Selector del ServiceMonitor cambiado

```text
[20:13:43] falla: selector del ServiceMonitor de pagos cambiado a app.kubernetes.io/name=pagoss
[20:16:23] alerta TicketeraServicioSinMetricas(pagos): firing
[20:16:23] targets del job pagos: sin datos
[20:16:54] notificación recibida:
  recibida: 2026-12-24T02:16:45+00:00
  título:   [ACTIVA: 1] TicketeraServicioSinMetricas en pagos
  mensaje:
    Activa: Prometheus no recibe métricas de pagos
    El target de pagos está caído o desapareció (pod, Service o ServiceMonitor) hace más de 2 minutos.
    Dashboard: http://localhost:3000/d/ticketera-servicios?var-service=pagos
[20:16:54] corrección: volver a aplicar observabilidad/prometheus/servicemonitors.yaml
servicemonitor.monitoring.coreos.com/pagos configured
[20:18:05] alerta TicketeraServicioSinMetricas(pagos): resuelta
[20:18:05] targets del job pagos: 1
```

El target no queda en `up == 0`: desaparece. Por eso la regla usa `absent(up{...} == 1)`, que cubre los dos casos.

### Collector detenido

```text
[20:18:14] falla: Collector en 0 réplicas
[20:20:55] alerta TicketeraCollectorCaido(otel-collector): firing
[20:21:25] notificación recibida:
  título:   [ACTIVA: 1] TicketeraCollectorCaido en otel-collector
    Prometheus no logra raspar otel-collector o el target desapareció hace más de 2 minutos: las trazas de los tres servicios no llegan a Jaeger.
    Dashboard: http://localhost:3000/d/ticketera-servicios?var-service=$__all
[20:21:25] corrección: collector-restaurar
[20:21:46] alerta TicketeraCollectorCaido(otel-collector): resuelta
```

### Ruta de Alertmanager rota

La falla cambia en el Secret de configuración el matcher de la ruta a `sistema="ticketeras"`. Después se reinicia el contenedor de Órdenes desde el nodo para disparar una alerta.

```text
[20:30:11] falla: la ruta de la ticketera busca sistema="ticketeras"
[20:31:31] configuración cargada: sistema="ticketeras"
[20:31:31] provoco un reinicio del contenedor de Órdenes
[20:31:51] alerta TicketeraPodReiniciandose(ordenes): firing
[20:32:36] receptores de Alertmanager para TicketeraPodReiniciandose: nulo
[20:33:36] SIN notificación con 'TicketeraPodReiniciandose' en 1 min
[20:33:36] corrección: scripts/instalar-metricas.sh
[20:33:53] instalar-metricas.sh terminó
[20:33:53] receptores ahora: ticketera
[20:33:53] notificación recibida:
  título:   [ACTIVA: 1] TicketeraPodReiniciandose en ordenes
    Activa: El pod ticketera/ordenes-87c7b4cd4-tssb4 se está reiniciando
    Dashboard: http://localhost:3000/d/ticketera-servicios?var-service=ordenes
    Pods: http://localhost:3000/d/ticketera-kubernetes?var-namespace=ticketera&var-service=ordenes
```

El síntoma es el que describe el README: la regla está en *Firing* y no llega nada. En Alertmanager se ve que la alerta va al receptor `nulo` y no a `ticketera`. `instalar-metricas.sh` vuelve a escribir la configuración desde Git, y la notificación pendiente sale apenas Alertmanager la recarga.

### Datasource quitado

```text
[20:24:37] falla: quitar el datasource prometheus
configmap/grafana-datasources-ticketera replaced
prometheus: NO EXISTE
loki: existe; prueba: OK Data source successfully connected.
jaeger: existe; prueba: OK Data source is working
alertmanager: existe; prueba: OK Alertmanager 0.35.1
[20:25:18] corrección: datasources.sh restaurar
prometheus: existe; prueba: OK Successfully queried the Prometheus API.
loki: existe; prueba: OK Data source successfully connected.
jaeger: existe; prueba: OK Data source is working
alertmanager: existe; prueba: OK Alertmanager 0.35.1
```

### Endpoint OTLP equivocado en Órdenes

Composición de las trazas de Inventario en Jaeger, por ventana:

```text
20:33:00-20:34:00 (antes):       inventario+ordenes+pagos=60
20:34:30-20:35:05 (con la falla): inventario+pagos=35
20:35:35-20:36:00 (corregido):   inventario+ordenes+pagos=25
```

El log de Órdenes en Loki, con `{namespace="ticketera", app="ordenes"} |~ "(?i)export"`:

```text
{"@timestamp":"2026-12-24T02:34:54.756080473Z","message":"Failed to export 60 spans. The request could not be executed.","logger_name":"io.opentelemetry.exporter.otlp.internal.GrpcExporter","thread_name":"OkHttp http://otel-collector.observability:4999/...","level":"ERROR",...}
```

## 6. Hallazgo: Inventario se reiniciaba con corte

En la primera vuelta del ensayo de latencia, `TicketeraErroresAltos` de Órdenes quedó *Pending* 43 s después de provocar la falla, sin que nadie hubiera inyectado errores. Prometheus mostró 17 `DEADLINE_EXCEEDED` en Órdenes al poner la latencia y 33 `UNAVAILABLE` al quitarla. Cada cambio de `scripts/fallas.sh` reinicia el pod.

Los logs explican el corte. El Deployment de Inventario usaba `strategy: Recreate`, así que el pod viejo se apagaba antes de que el nuevo estuviera listo:

```text
20:13:43 inventario INFO Commencing graceful shutdown. Waiting for active requests to complete
20:13:43 inventario INFO Completed gRPC server shutdown
20:13:45 inventario INFO Migración terminada
20:13:47 inventario INFO Siembra terminada
20:13:49 inventario INFO Starting Aplicacion v0.1.0-SNAPSHOT using Java 21.0.13.1
20:13:49 ordenes    ERROR Llamada gRPC terminada DEADLINE_EXCEEDED 5016
```

El corte dura unos 6 s, pero Órdenes falla más tiempo: cuando el canal gRPC pierde la conexión, reintenta con espera exponencial y, mientras tanto, cada llamada termina en `UNAVAILABLE`.

Se midió un reinicio de Inventario (`kubectl rollout restart`) con cada estrategia, contando en Loki las llamadas de Órdenes que no terminaron en `OK` durante el reinicio y el minuto siguiente:

| Estrategia | Llamadas | Con error |
|---|---|---|
| `Recreate` | 76 | 31 (26 `DEADLINE_EXCEEDED`, 5 `UNAVAILABLE`) |
| `RollingUpdate` con `maxUnavailable: 0` | 76 | 1 (`UNAVAILABLE`) |
| `RollingUpdate` con `maxUnavailable: 0` y `preStop` de 5 s | 74 y 76 | 0 y 0 |

`maxUnavailable: 0` hace que el pod nuevo esté listo antes de apagar el viejo. La espera de `preStop` deja que el Service saque al pod viejo de sus endpoints antes de que deje de atender, así que ninguna llamada nueva le llega mientras se apaga. Dos pods pueden convivir durante el cambio porque la siembra inserta con `ON CONFLICT DO NOTHING` y la migración no hace nada si el esquema está al día.

El cambio quedó en [`infra/apps/inventario.yaml`](../../infra/apps/inventario.yaml). Con él, el ensayo de latencia de la sección 5 tuvo cero errores en Órdenes en 501 s, como espera [métricas y alertas](../metricas-y-alertas.md#7-cómo-disparar-cada-alerta). Pagos sigue con `Recreate` a propósito: un solo pod escribe en el registro de cobros, y su reinicio solo atrasa el consumo de Kafka.

## 7. Capturas

Rango de las tres: desde las 20:10 hasta el final del ensayo de errores.

**Las alertas del ensayo.** `ALERTS{alertstate="firing", sistema="ticketera"}`: cada punto es un minuto con la alerta activa. Se ven las de la primera vuelta (20:16 a 20:24), la de reinicio de Órdenes con la ruta rota (20:32 a 20:44) y la de errores del final.

![Alertas en firing durante el ensayo](ensayo-local-completo-20261223/1-alertas-del-ensayo.png)

**El dashboard de servicios.** Los dos picos de 10 s en la latencia, de las 20:15 y las 20:25, son los de `Recreate`: llamadas que esperaron los 5 s del plazo. Con `RollingUpdate`, la latencia de 1,5 s de las 20:37 deja una meseta de unos 2,4 s y la tasa de errores queda en cero. A la derecha están los errores del 30 % en Órdenes y, abajo, sus logs `WARN` y `ERROR` con el `trace_id`.

![Dashboard de servicios durante el ensayo](ensayo-local-completo-20261223/2-servicios-durante-el-ensayo.png)

**Una compra en una sola traza.** 9 spans de Órdenes, Inventario y Pagos. El botón *Related logs* abre al lado los logs de esa traza en Loki.

![Traza de una compra con sus logs](ensayo-local-completo-20261223/3-traza-de-una-compra.png)

### Notificaciones recibidas

Lo que recibió el receptor durante todo el ensayo:

```text
20:10:15  [ACTIVA: 1] TicketeraServicioSinMetricas en ordenes
20:12:32  [ACTIVA: 1] TicketeraServicioSinMetricas en inventario
20:14:45  [RESUELTA] TicketeraServicioSinMetricas en ordenes
20:14:45  [RESUELTA] TicketeraServicioSinMetricas en inventario
20:16:45  [ACTIVA: 1] TicketeraServicioSinMetricas en pagos
20:16:56  [ACTIVA: 1] TicketeraP95Alto en ordenes
20:17:11  [ACTIVA: 1] TicketeraP95Alto en inventario
20:19:56  [ACTIVA: 1] TicketeraErroresAltos en ordenes
20:21:15  [ACTIVA: 1] TicketeraCollectorCaido en otel-collector
20:21:45  [RESUELTA] TicketeraServicioSinMetricas en pagos
20:22:11  [RESUELTA] TicketeraP95Alto en inventario
20:24:56  [RESUELTA] TicketeraErroresAltos en ordenes
20:26:15  [RESUELTA] TicketeraCollectorCaido en otel-collector
20:26:56  [RESUELTA] TicketeraP95Alto en ordenes
20:27:41  [ACTIVA: 1] TicketeraP95Alto en ordenes
20:33:52  [ACTIVA: 1] TicketeraPodReiniciandose en ordenes
20:33:52  [RESUELTA] TicketeraP95Alto en ordenes
20:39:41  [ACTIVA: 1] TicketeraP95Alto en inventario
20:39:41  [ACTIVA: 1] TicketeraP95Alto en ordenes
20:43:52  [RESUELTA] TicketeraPodReiniciandose en ordenes
20:44:41  [RESUELTA] TicketeraP95Alto en inventario
20:49:41  [RESUELTA] TicketeraP95Alto en ordenes
20:51:11  [ACTIVA: 1] TicketeraErroresAltos en ordenes
20:56:11  [RESUELTA] TicketeraErroresAltos en ordenes
```

Tres de estas no vienen de una falla provocada:

- **Las dos primeras salen de `levantar.sh`.** Prometheus se instala antes que los servicios, así que `TicketeraServicioSinMetricas` dispara entre las 20:04 y las 20:10 y se resuelve sola cuando los servicios arrancan. Con un canal real, levantar el entorno desde cero manda esos avisos. Las horas de llegada son más tardías porque el receptor falso se desplegó después de `levantar.sh` y Alertmanager reintentó el envío.
- **`TicketeraP95Alto` de Órdenes de las 20:27 salió de la medición con `Recreate`** de la sección 6: llamadas que esperaron 5 s.

## 8. Limitaciones

- El canal fue un receptor falso con el formato de Discord. El envío a un canal real necesita el webhook, el bot o la cuenta SMTP del grupo en `practica6/.env`.
- Las imágenes de los servicios salieron de la caché. Sin caché hay que descargar las imágenes base y las dependencias de Maven y de Go. Se midió aparte, en un builder de buildx vacío: Pagos 1 min 34 s, Inventario 2 min 1 s y Órdenes 2 min 30 s. En un equipo nuevo, `levantar.sh` tarda unos 6 minutos más.
- Se probó en Linux x86_64. No se probó en macOS, en Windows con WSL2 ni en arm64.
