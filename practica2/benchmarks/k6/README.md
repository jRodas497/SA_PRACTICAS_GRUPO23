# Venta flash con k6 gRPC (T16)

Rampa de 0 a 500 usuarios virtuales (VUs) contra un servicio de eventos. Cada VU abre una conexión
gRPC, la reutiliza y repite una llamada sin pausa. El mismo script sirve para los 4 lenguajes: solo
cambian las variables. `scripts/benchmark.sh` lo llama en el escenario `flash` con la interfaz de
`docs/metodologia.md` (sección 6).

| Archivo | Qué hace |
|---|---|
| `flash.js` | Escenario k6: rampa, conexión por VU, códigos gRPC, validación y latencia por tramo de VUs |
| `resumen.js` | Convierte las métricas finales de k6 en `k6-summary.json` y en el texto de consola |
| `run_flash.sh` | Calentamiento y corrida medida en Docker (`grafana/k6:2.4.0`, fijada por digest), con el CPU de k6 limitado y medido |

## Uso

```bash
# Desde el orquestador (lo normal):
scripts/benchmark.sh --mode pilot --langs java --scenarios flash

# A mano, con el servicio corriendo en la red NETWORK con el alias eventos:
benchmarks/k6/run_flash.sh obtener results/pilot/k6/java/obtener
RPC=listar OUT_DIR=results/pilot/k6/java/listar benchmarks/k6/run_flash.sh

# Sin Docker, con k6 v2.4.0 local (sirve para probar el escenario):
RPC=obtener TARGET=localhost:50051 PROTO_DIR=proto PAYLOAD=benchmarks/ghz/payloads/obtener.json \
  RESUMEN=/tmp/k6-summary.json MAX_VUS=50 RAMP_S=10 k6 run benchmarks/k6/flash.js
```

| Variable | Defecto | Significado |
|---|---|---|
| `RPC` | (requerida) | `obtener` o `listar`; a mano, primer argumento |
| `OUT_DIR` | (requerida) | Carpeta de salida; a mano, segundo argumento |
| `TARGET` | `eventos:50051` | Servicio medido |
| `NETWORK` | `ticketera-net` | Red de Docker donde corre k6 |
| `MAX_VUS` | `500` | VUs al final de la rampa |
| `RAMP_S` | `60` | Duración de la rampa de 0 a `MAX_VUS` |
| `WARMUP_S` | `30` | Calentamiento con la misma rampa comprimida; `0` lo omite |
| `MESETA_S` | `0` | Segundos extra en `MAX_VUS` (opcional; el ADR 0003 propone rampa sola) |
| `TIMEOUT_S` | `5` | Deadline de cada llamada y de la conexión (igual que ghz `-t 5s`) |
| `PAUSA_MS` | `0` | Pausa entre llamadas de un VU (0 = modelo cerrado sin pausa, como ghz) |
| `VALIDAR_CADA` | `1000` | Además de la primera llamada de cada VU, valida el contenido de 1 de cada N |
| `LOADGEN_CPUS` | `8` | Límite de CPU del contenedor de k6, el mismo que usa ghz |
| `PAYLOADS_DIR` | `benchmarks/ghz/payloads` | Los mismos payloads que ghz (`obtener.json`, `listar.json`) |
| `CRUDO` | `filtrado` | `filtrado`, `completo` (todas las métricas por solicitud) o `no` |
| `K6_IMAGE` | `grafana/k6:2.4.0@sha256:d41b…` | Imagen de k6 |

## Salida en `OUT_DIR`

| Archivo | Contenido |
|---|---|
| `k6-summary.json` | Resumen de la corrida medida (campos abajo) y `metrics`, las métricas de k6 en su formato estándar |
| `k6-generador.json` | CPU de k6: límite, media, máximo, media del quinto de muestras más alto y `saturado` |
| `k6-stats.csv` | Muestras de `docker stats` del contenedor `ticketera-k6` (mismas columnas que `stats.csv`) |
| `k6-raw.csv.gz` | Crudo filtrado: una fila `grpc_req_duration` por solicitud (ms y código gRPC en `status`), respuestas no OK, excepciones, fallos de conexión y `vus` por segundo. El tag `tramo_vus` va en `extra_tags` |
| `k6.stdout`, `k6.stderr`, `k6.exitcode` | Consola y código de salida de k6 |
| `k6-params.env` | Parámetros, imagen y commit |
| `measure.start`, `measure.end` | Hora UTC (ms) de inicio y fin de la medición, para cruzar con `stats.csv` |
| `warmup-summary.json`, `warmup.*` | Lo mismo para el calentamiento; no se usa en resultados |

`scripts/summarize.py` lee de `metrics` las latencias p50, p95 y p99 (`grpc_req_duration`), el
total y el RPS (`iterations`) y la tasa de errores (`1 - checks.rate`). Los campos propios:

| Campo | Definición |
|---|---|
| `solicitudes` | Llamadas hechas (con respuesta o con excepción del cliente) |
| `intentos` | `solicitudes` + `fallos_conexion` |
| `ok`, `errores`, `tasa_errores` | `errores = intentos - ok`; la tasa se calcula sobre `intentos` (igual a `1 - checks.rate`) |
| `rps`, `rps_ok` | Por segundo de `duracion_real_s`; `iteraciones_por_s` va aparte |
| `codigos` | Respuestas por código gRPC; `RESPUESTA_INVALIDA` = OK con contenido incorrecto |
| `latencia_ms` | p50, p95, p99, min, avg, max y n de `grpc_req_duration` |
| `latencia_ms_por_tramo_vus` | Lo mismo por quinto de la rampa (1-100, …, 401-500 VUs) |
| `vus` | `max_activos_vistos`, `alcanzo_objetivo` y `con_meseta` |
| `respuestas_validadas` | Respuestas OK cuyo contenido se revisó |

Códigos de salida de `run_flash.sh`: `0` bien (los errores gRPC del servicio son resultados, no
fallos); `1` sin resumen (ver `k6.stderr`); `2` parámetro o payload inválido; `3` con meseta y sin
llegar a `MAX_VUS`. El orquestador marca la corrida `FAILED` con cualquier código distinto de 0.

## Decisiones y evidencia

Evidencia de pilotos locales contra Java (`--cpus 1 --memory 512m`), en una máquina con otros
contenedores activos. **No son resultados oficiales.**

- **Una conexión por VU.** Así se comporta un usuario real. Tiene un efecto grande: contra el mismo
  Go en un núcleo, ghz con c=100 dio 32 315 rps con 10 conexiones y 18 357 rps con 100, con el
  servicio igual de ocupado (76–80 %). **Los números de k6 no se comparan directamente con los de
  ghz**: el modelo de conexiones es distinto.
- **Rampa sola por defecto.** Así lo propone el ADR 0003. k6 activa el último VU en el instante
  final de la rampa: sin meseta, dos corridas iguales (50 VUs) vieron una 49/50 y otra 50/50. Por eso
  `vus_activos_vistos` (registrado desde las iteraciones, porque el gauge `vus` se muestrea cada
  segundo) solo es un aviso; con `MESETA_S` > 0 pasa a ser un umbral y `run_flash.sh` sale con 3.
- **Un `check` por intento.** Produce la métrica estándar `checks`, de la que `summarize.py` saca la
  tasa de errores sin cambios en su código.
- **Contenido validado por muestreo.** Convertir la respuesta de `ListarEventos` a objetos JS costó
  957 ms de CPU de k6 por cada 1 000 solicitudes; descartándola, 359 ms. Con todo decodificado, el
  servicio dio 7 127 rps y p99 de 119 ms; con muestreo, 8 090 rps y 90 ms: el generador estaba
  frenando la medición. El código gRPC se revisa en todas las llamadas.
- **Generador limitado y medido.** k6 corre en el contenedor `ticketera-k6` con
  `--cpus LOADGEN_CPUS` (8 por defecto, como ghz) y se muestrea con `docker stats`; `saturado` es verdadero si
  la media del quinto de muestras más alto llega al 90 % del límite. Rampa completa de obtener
  (500 VUs, 60 s, Java en frío más 30 s de calentamiento): con 4 CPU k6 llegó a 321 % (80 % del
  límite) y Java a 99 %, 16 677 rps; sin límite (12 CPU) k6 usó 428 % y Java seguía en 99 %, con
  15 183 rps. El cuello de botella es el servicio y más CPU para k6 no aumenta el RPS. Esa corrida
  vio 499/500 VUs: el aviso sin meseta también ocurre con 500.
- **Crudo filtrado.** El CSV completo de k6 trae 6 filas por solicitud (68 MB en una prueba de 13 s).
  Filtrado y comprimido pesó 5.5 MB por corrida de obtener (1 000 829 solicitudes). Escribirlo le
  costó al generador alrededor de 3 % de RPS (17 169 sin crudo, 16 677 con él, dentro del ruido
  entre corridas) y unos 4 s de posproceso al final.

## Pendiente de acordar con el equipo

- La meseta (`MESETA_S`) y la forma del calentamiento (misma rampa en `WARMUP_S`).
- El enunciado exige subir los crudos: `k6-summary.json` (con `metrics`) es la salida JSON de k6;
  `k6-raw.csv.gz` suma ~5 MB por corrida (~130 MB las 24 corridas flash). Acordar si va completo.
