# Métricas, alertas y tráfico

Este documento explica cómo se instalan Prometheus, Alertmanager y Grafana, qué alertas hay y adónde llegan, cómo se genera tráfico de compras y cómo se revisa que todo funcione. Los nombres de métricas, puertos y dashboards salen del [contrato](contrato-integracion.md).

## Índice

1. [Instalación](#1-instalación)
2. [Qué se raspa](#2-qué-se-raspa)
3. [Alertas](#3-alertas)
4. [Notificaciones](#4-notificaciones)
5. [Tráfico de compras](#5-tráfico-de-compras)
6. [Verificación](#6-verificación)
7. [Cómo disparar cada alerta](#7-cómo-disparar-cada-alerta)
8. [Validación sin clúster](#8-validación-sin-clúster)
9. [Decisiones técnicas](#9-decisiones-técnicas)

## 1. Instalación

Se usa kube-prometheus-stack 96.9.3 (Prometheus v3.17.0, Alertmanager v0.35.1 y el chart de Grafana 15.5.2), con el release `kube-prometheus-stack` en `observability`. `scripts/levantar.sh` lo instala justo después de crear el clúster y antes de Kafka, así los ServiceMonitor de Kafka y de las trazas ya encuentran sus CRD.

Antes hay que copiar el archivo de ejemplo, desde `practica6/`, y poner al menos la contraseña de Grafana:

```bash
cp .env.example .env
```

| Variable | Obligatoria | Qué es |
|---|---|---|
| `GRAFANA_ADMIN_PASSWORD` | sí | Contraseña del usuario de Grafana |
| `GRAFANA_ADMIN_USER` | no, `admin` | Usuario de Grafana |
| `GRAFANA_URL` | no, `http://localhost:3000` | Se antepone a la ruta del dashboard en cada notificación |
| `CANAL_ALERTAS` | no | `discord`, `telegram` o `correo`; vacío instala igual, pero no notifica |
| `DISCORD_WEBHOOK_URL` | con Discord | Webhook del canal |
| `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` | con Telegram | Token del bot e id numérico del chat |
| `CORREO_SMARTHOST`, `CORREO_USUARIO`, `CORREO_CONTRASENA`, `CORREO_DESDE`, `CORREO_PARA` | con correo | Servidor SMTP con puerto, cuenta, contraseña, remitente y destino |

Las variables del entorno ganan sobre las de `.env`, y `.env` no se sube a Git. Con eso se instala o se actualiza solo esta parte:

```bash
scripts/instalar-metricas.sh
```

Lo que hace el script, en orden:

1. Revisa las variables. `scripts/levantar.sh` corre esto mismo con `scripts/instalar-metricas.sh comprobar` antes de construir nada, para no fallar a la mitad.
2. Crea el Secret `kube-prometheus-stack-grafana` con `admin-user` y `admin-password`. Es el mismo nombre y las mismas claves que crearía el chart, así que [`scripts/datasources.sh`](../scripts/datasources.sh) sigue leyendo las credenciales igual. Si la contraseña cambia, reinicia Grafana.
3. Crea `alertmanager-ticketera-canal` con la credencial del canal y `alertmanager-kube-prometheus-stack-alertmanager` con la configuración de Alertmanager y las plantillas. Los dos llevan `helm.sh/resource-policy: keep`, para que Helm no los borre si antes había un Secret del chart con ese nombre.
4. Corre `helm upgrade --install` con `-f observabilidad/prometheus/values-kube-prometheus-stack.yaml` y después `-f observabilidad/grafana/values-kube-prometheus-stack.yaml`, que no se modifica. Solo usa opciones que existen en Helm 3.21 y en Helm 4.
5. Aplica `infra/monitoreo/`, los ServiceMonitor de los servicios y las reglas, envueltas en el PrometheusRule `ticketera`.

Lo que cambian los values de [`observabilidad/prometheus/`](../observabilidad/prometheus/values-kube-prometheus-stack.yaml) respecto del chart:

- Apaga el controller manager, el scheduler, etcd y kube-proxy, y sus reglas: en kind escuchan solo dentro del nodo y sus targets quedarían siempre abajo. También apaga Windows.
- El node exporter no monta la raíz del host, que en los nodos de kind falla.
- Prometheus guarda 24 h (o 2 GB), raspa cada 15 s y tiene memoria acotada; también la tienen el operador, Alertmanager y kube-state-metrics.
- Alertmanager usa la configuración del Secret que arma el script (`useExistingSecret`) y monta el Secret del canal en `/etc/alertmanager/secrets/alertmanager-ticketera-canal/`.
- Grafana toma el usuario y la contraseña del Secret de arriba (`grafana.admin.existingSecret`).

Para entrar a Grafana:

```bash
kubectl -n observability port-forward svc/kube-prometheus-stack-grafana 3000:80
```

## 2. Qué se raspa

Los ServiceMonitor de Órdenes, Inventario y Pagos están en [`observabilidad/prometheus/servicemonitors.yaml`](../observabilidad/prometheus/servicemonitors.yaml): puerto `metricas`, cada 15 s, con `honorLabels: true` para que la etiqueta `service` de los servicios no se renombre. Los de Kafka, el Collector y Jaeger están en [`infra/monitoreo/`](../infra/monitoreo/). Todos llevan `release: kube-prometheus-stack`, que es lo que busca Prometheus. El `job` de cada target es el nombre del Service: `ordenes`, `inventario`, `pagos`, `ticketera-kafka-exporter`, `otel-collector` y `jaeger`.

## 3. Alertas

Las reglas están en [`observabilidad/prometheus/reglas.yaml`](../observabilidad/prometheus/reglas.yaml) y sus pruebas en `reglas-test.yaml`. Todas llevan `sistema: ticketera` y la anotación `dashboard` con la ruta relativa de Grafana.

| Alerta | Cuándo | Durante | Severidad | Dashboard |
|---|---|---|---|---|
| `TicketeraErroresAltos` | Más del 5 % de las llamadas de un servicio con código distinto de `OK` | 5 min | critical | `/d/ticketera-servicios?var-service=<servicio>` |
| `TicketeraP95Alto` | p95 de un servicio mayor que 0.5 s | 2 min | warning | `/d/ticketera-servicios?var-service=<servicio>` |
| `TicketeraPodReiniciandose` | Algún contenedor de `ticketera`, `kafka` u `observability` se reinició en los últimos 10 min | al momento | warning | `/d/ticketera-servicios?var-service=<servicio o All>` y además `/d/ticketera-kubernetes` |
| `TicketeraServicioSinMetricas` | El target de `ordenes`, `inventario` o `pagos` está abajo o ya no existe | 2 min | critical | `/d/ticketera-servicios?var-service=<servicio>` |
| `TicketeraCollectorCaido` | El target `otel-collector` está abajo o ya no existe | 2 min | critical | `/d/ticketera-servicios?var-service=All` |

Las dos últimas usan `absent(up{...} == 1)`. Así disparan cuando `up` vale 0, pero también cuando el target desaparece: un Deployment en 0 réplicas, un Service borrado o un ServiceMonitor que ya no coincide. Con `up == 0` solo, esos casos no harían ruido porque ya no hay serie que valga 0.

La alerta de reinicios saca `service` del nombre del pod cuando es uno de los tres servicios. Para pods de Kafka o del stack queda sin `service` y el enlace abre el dashboard con todos. Como el dashboard de servicios no muestra reinicios, la alerta trae también la anotación `dashboard_kubernetes`, que la notificación agrega como segundo enlace.

El 5 % de errores cuenta también `FAILED_PRECONDITION` (asiento ocupado), como dice el contrato. Por eso el tráfico pide asientos libres.

## 4. Notificaciones

Las plantillas están en [`observabilidad/alertmanager/`](../observabilidad/alertmanager/): `discord.yaml`, `telegram.yaml`, `correo.yaml` y `sin-canal.yaml`, más `ticketera.tmpl` con el texto de los mensajes. Ninguna tiene credenciales. El token, el webhook o la contraseña se leen como archivo del Secret `alertmanager-ticketera-canal`. Los datos que no son secretos, como el chat de Telegram o las direcciones de correo, el script los reemplaza en la plantilla.

- La ruta raíz va a un receptor vacío (`nulo`). Solo las alertas con `sistema="ticketera"` van al canal. Las del propio stack (`Watchdog`, las de Kubernetes) se ven en Alertmanager, pero no se envían.
- Se agrupan por `alertname` y `service`: se espera 30 s antes del primer aviso, 5 min entre cambios del grupo y se repite cada 4 h si sigue activa. También se avisa cuando se resuelve.
- Cada mensaje trae el resumen, la descripción y el enlace `GRAFANA_URL + dashboard`. `GRAFANA_URL` va en `grafana-url.tmpl`, que genera el script.

Al levantar desde cero, Prometheus queda listo antes que los servicios y el Collector. Si `desplegar-servicios.sh` tarda más de 2 minutos, llegan avisos de `TicketeraServicioSinMetricas` y `TicketeraCollectorCaido`, y a veces de reinicios de pods que arrancan antes que Kafka. Se resuelven solos cuando todo queda arriba, y también llega ese aviso.

Sin `CANAL_ALERTAS` se instala con `sin-canal.yaml` y el script avisa. Para cambiar de canal se edita `.env` y se repite `scripts/instalar-metricas.sh`. Alertmanager recarga la configuración solo, en menos de un minuto.

Cómo conseguir los datos de cada canal:

- **Discord:** en el canal, Editar canal > Integraciones > Webhooks > Nuevo webhook > Copiar URL.
- **Telegram:** se crea el bot con @BotFather y se agrega al grupo. El id del grupo aparece en `https://api.telegram.org/bot<token>/getUpdates` después de mandar un mensaje en el grupo (empieza con `-100`).
- **Correo:** con Gmail, `smtp.gmail.com:587` y una contraseña de aplicación de la cuenta, no la contraseña normal.

## 5. Tráfico de compras

[`trafico/compras.js`](../trafico/compras.js) es un script de k6 (imagen `grafana/k6:2.4.0`) que corre como Job dentro del clúster y llama a `CrearOrden` en `ordenes.ticketera:50051`.

- Por defecto hace 1 compra por segundo durante 30 minutos. Las dos cosas se pueden cambiar.
- Recorre en orden los 1216 asientos de [`servicios/inventario/fixtures/asientos.csv`](../servicios/inventario/fixtures/asientos.csv). El script mete el CSV en el ConfigMap del Job directo desde esa carpeta, sin copiarlo.
- El primer asiento depende de la hora: avanza al mismo ritmo que las compras. Así, una corrida nueva no repite los asientos que la anterior todavía tiene reservados.
- Cada corrida genera claves nuevas (`k6-<corrida>-<número>`), así que no reutiliza las órdenes de la corrida anterior.
- Una reserva dura 10 minutos. Con 1 compra/s la vuelta completa tarda unos 20 minutos, y al volver a un asiento ya está libre. Con más de 2 compras/s la vuelta es más corta que una reserva, aparecen asientos ocupados y suben los errores.

Para iniciar con los valores por defecto:

```bash
scripts/generar-trafico.sh iniciar
```

Para 2 compras por segundo durante una hora:

```bash
scripts/generar-trafico.sh iniciar 2 1h
```

Para ver el estado y para detenerlo:

```bash
scripts/generar-trafico.sh estado
scripts/generar-trafico.sh detener
```

## 6. Verificación

Con el tráfico corriendo desde hace al menos dos minutos:

```bash
scripts/verificar.sh
```

Revisa los targets (los tres servicios, el Collector, Jaeger, el Kafka Exporter y kube-state-metrics), que estén cargadas las cinco reglas, la configuración de Alertmanager y su conexión con Prometheus, `ticketera_requests_total` de los tres servicios, el lag de Pagos y que `ticketera_orders_created_total` haya crecido en los últimos 2 minutos. Cada fallo dice qué revisar, y el script sale con 1 si algo falló.

## 7. Cómo disparar cada alerta

Latencia en Inventario: dispara `TicketeraP95Alto` en Inventario y en Órdenes, porque Órdenes espera a Inventario. Con 1.5 s no hay errores, porque el plazo de Órdenes hacia Inventario es de 5 s.

```bash
scripts/fallas.sh latencia inventario 1500ms
scripts/fallas.sh latencia inventario 0s
```

Errores en Órdenes: dispara `TicketeraErroresAltos` a los 5 minutos.

```bash
scripts/fallas.sh errores ordenes 0.3
scripts/fallas.sh errores ordenes 0
```

Collector detenido: el target desaparece y dispara `TicketeraCollectorCaido`.

```bash
scripts/fallas.sh collector-detener
scripts/fallas.sh collector-restaurar
```

Pagos sin réplicas: dispara `TicketeraServicioSinMetricas` para `pagos`.

```bash
kubectl -n ticketera scale deploy/pagos --replicas 0
kubectl -n ticketera scale deploy/pagos --replicas 1
```

Un reinicio de contenedor: dispara `TicketeraPodReiniciandose`. El comando detiene el contenedor de Órdenes desde el nodo de kind, y Kubernetes lo vuelve a arrancar.

```bash
docker exec ticketera-p6-control-plane sh -c 'crictl stop $(crictl ps -q --name "^ordenes$")'
```

## 8. Validación sin clúster

Las reglas, las configuraciones de Alertmanager, el script de k6 y los manifiestos se pueden revisar sin clúster, con contenedores de versión fija. Desde `practica6/`:

```bash
docker run --rm --entrypoint promtool -v "$PWD/observabilidad/prometheus":/r:ro -w /r quay.io/prometheus/prometheus:v3.17.0 check rules reglas.yaml
docker run --rm --entrypoint promtool -v "$PWD/observabilidad/prometheus":/r:ro -w /r quay.io/prometheus/prometheus:v3.17.0 test rules reglas-test.yaml
docker run --rm -v "$PWD":/p6:ro -w /p6/trafico grafana/k6:2.4.0 inspect -e ASIENTOS=../servicios/inventario/fixtures/asientos.csv -e PROTO_DIR=../servicios/ordenes/proto compras.js
```

Para Alertmanager, primero se arma la configuración en una carpeta y después se valida con amtool. El ejemplo es con Discord; con los otros canales es igual, cambiando las variables:

```bash
mkdir -p /tmp/am/config /tmp/am/secretos && touch /tmp/am/secretos/webhook_url
GRAFANA_ADMIN_PASSWORD=x CANAL_ALERTAS=discord DISCORD_WEBHOOK_URL=https://discord.invalid/x scripts/instalar-metricas.sh renderizar /tmp/am/config
docker run --rm --entrypoint amtool -v /tmp/am/config:/etc/alertmanager/config:ro -v /tmp/am/secretos:/etc/alertmanager/secrets/alertmanager-ticketera-canal:ro quay.io/prometheus/alertmanager:v0.35.1 check-config /etc/alertmanager/config/alertmanager.yaml
```

## 9. Decisiones técnicas

| Decisión | Por qué | Qué se descartó |
|---|---|---|
| `absent(up{...} == 1)` para servicio sin métricas y Collector caído | Dispara con el target abajo y también cuando desaparece | `up == 0`, que se queda callado si ya no hay target |
| Una regla de servicio sin métricas por servicio, con `service` fijo | `absent` no conserva etiquetas cuando la expresión es una comparación; así la alerta sabe de qué servicio es | Una sola regla con `absent` por `job`, que llegaría sin `service` |
| Configuración de Alertmanager en un Secret que arma el script | Las credenciales no pasan por los values ni por la historia de Helm, y las plantillas quedan en Git sin datos reales | `alertmanager.config` en los values con `--set` |
| Credenciales montadas como archivo (`*_file`) | El Secret con la configuración no tiene ningún token adentro | El token escrito en `alertmanager.yaml` |
| Ruta raíz a `nulo` y solo `sistema="ticketera"` al canal | El stack trae decenas de alertas de Kubernetes (`Watchdog`, por ejemplo) que llenarían el canal | Mandar todo y filtrar en el canal |
| Secret de Grafana con el nombre que usaría el chart | `scripts/datasources.sh` y el port-forward siguen igual | Un Secret con otro nombre, que obligaba a tocar esos scripts |
| `ticketera_orders_created_total` con el cliente de Prometheus | Micrometer quita el sufijo `_created` y la métrica quedaba como `ticketera_orders_total`, que no es la del contrato ni la del dashboard de negocio | Renombrar la métrica en el contrato |
| Plazo de 5 s hacia Inventario | Una latencia inyectada de 1 a 2 s se ve como p95 alto y no como errores `DEADLINE_EXCEEDED` | Un plazo corto, de 1 s o menos |
| k6 en un Job del clúster, con tasa constante | Llega a Órdenes por el Service, como un cliente real, y la tasa no depende de cuánto tarde cada respuesta | `ghz`, que no recorre un CSV en orden, y correr k6 desde la máquina con port-forward |
| Desplazamiento del primer asiento según la hora | Una corrida nueva no choca con las reservas de la anterior, que duran 10 minutos | Empezar siempre en el primer asiento, que daría asientos ocupados al repetir |

