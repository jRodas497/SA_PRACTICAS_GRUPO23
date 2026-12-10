# Metodologia y operacion (infraestructura de benchmarks)

Indice: 1. Dependencias · 2. Comandos · 3. Limites · 4. Parametros de carga · 5. Identificacion de corridas · 6. Interfaces con k6 y recolector · 7. Interpretar errores · 8. .NET: JIT, GC y runtime · 9. Pendientes

## 1. Dependencias y versiones fijadas

Solo se necesita en el anfitrion: Docker (con Compose v2), Python 3, GNU Make, bash. Todo lo demas corre en contenedores.

| Componente | Version |
|---|---|
| ghz | v0.120.0 (compilado desde el tag oficial, imagen `ticketera/loadgen:1.0.0`, base `alpine:3.21.0`, Go `1.23.4`) |
| healthprobe | sonda propia (`benchmarks/ghz/probe`), `google.golang.org/grpc v1.68.1` |
| .NET SDK / runtime | `8.0.404` / `aspnet:8.0.11-jammy-chiseled` |
| Paquetes .NET | Grpc.AspNetCore 2.67.0, Grpc.HealthCheck 2.67.0 (pruebas: xUnit 2.9.2, Mvc.Testing 8.0.11) |
| k6 | 2.4.0 (`grafana/k6:2.4.0`, fijada por digest) |
| Recolector y procesamiento | Python 3, solo biblioteca estandar |

Ningun componente usa `latest`. El hardware (CPU, RAM, kernel, Docker) se guarda en el `manifest.json` de cada corrida.

## 2. Comandos

```
make check                        # dependencias, hardware, hash del dataset
make build                        # imagenes de servicios y generador
make pilot LANGS=dotnet           # humo: 5 s calentamiento / 10 s medicion / 1 rep -> results/pilot (no oficial)
make benchmark                    # oficial: 30 s / 60 s / 3 reps -> results/raw, luego results/processed
make summarize                    # solo reprocesa crudos
make test-dotnet                  # xUnit (13 pruebas) dentro del contenedor
scripts/benchmark.sh --help       # opciones: --mode --langs --rpcs --scenarios --reps --skip-build
```

Flujo de cada corrida (`scripts/benchmark.sh`): estado limpio -> `compose create` solo del servicio -> verificar limites con `docker inspect` -> generador de carga persistente -> recolector -> `docker start` y sondeo de salud hasta `SERVING` -> reposo -> calentamiento -> medicion -> logs, manifiesto -> detener todo. Se mide un servicio a la vez; si faltan Dockerfile/imagen de un lenguaje se omite con aviso (nunca se inventa un resultado).

## 3. Limites de recursos

`docker-compose.yml` fija `cpus: 1.0`, `mem_limit: 512m`, `memswap_limit: 512m` por servicio. El runner **aborta** la corrida si `docker inspect` no muestra `NanoCpus=1000000000` y `Memory=536870912`; ambos valores quedan en el manifiesto. El generador corre en la misma maquina con su propio limite (`LOADGEN_CPUS`, 8 por defecto y en la corrida oficial; con 2 y con 4 se observo saturacion en los pilotos, ver 7).

## 4. Parametros de carga

| Escenario | Herramienta | Parametros |
|---|---|---|
| constant | ghz | 100 solicitudes **concurrentes** (`-c 100`, `-r 0` sin limite de RPS), 60 s, 10 conexiones, timeout 5 s, 30 s de calentamiento aparte (`warmup.json.gz`, no se mide) |
| flash | k6 (Juan José Rodas Mansilla) | rampa 0 -> 500 VUs en 60 s sin meseta (propuesta, ver ADR 0003) |

Payload: `benchmarks/ghz/payloads/obtener.json` (1000 IDs en round-robin) y `listar.json` (`{}`). Cada repeticion reinicia el servicio (arranque en frio) y repite el calentamiento. Reposo: `IDLE_S` (15 s oficial) tras `SERVING`.

## 5. Identificacion y estructura de resultados

```
results/raw/<lenguaje>/<rpc>/<escenario>/run-<n>/
  manifest.json   run_id, lenguaje, rpc, escenario, rep, estado, fecha, commit, hash dataset, limites efectivos,
                  parametros, version de herramientas, hardware, tiempo a SERVING, tamano de imagen
  ghz.json.gz     salida cruda de ghz (medicion)      warmup.json.gz   calentamiento (no usar)
  stats.csv       docker stats del servicio y del generador (CPU % con 100 = 1 vCPU, memoria)
  phases.csv      marcas epoch: serving, idle_*, load_begin/load_end ...
  service.log  ghz.stderr  ghz-params.env  status
```

`status`: `OK`, `FAILED` o `SKIPPED` (con `reason`). Nada se sobrescribe: un reintento crea `run-<n>-retry-<k>`; los fallidos se conservan. `scripts/summarize.py` genera `runs.csv` (todas) y `summary.csv` (mediana y min-max sobre corridas OK). La mediana de p95 por corrida **no** es el p95 global. El tiempo de arranque usa `/proc/uptime` (monotonico, 10 ms), desde justo antes de `docker start` (sin build ni pull) hasta la primera sonda `SERVING`; incluye el sondeo (intervalo 0.1 s + ~50 ms del `docker exec`, timeout 120 s).

## 6. Interfaces esperadas de Jorge Manuel Atz Muñoz y Juan José Rodas Mansilla

- `benchmarks/k6/run_flash.sh` (ejecutable, Juan José Rodas Mansilla). Entorno: `TARGET`, `NETWORK`, `RPC` (obtener|listar), `WARMUP_S`, `RAMP_S`, `MAX_VUS`, `OUT_DIR`. Debe escribir `k6-summary.json` en `OUT_DIR`. Si no existe, la corrida flash queda `SKIPPED`.
- `benchmarks/metrics/collect.sh start|stop <dir_corrida> <contenedor> <loadgen>` (opcional, Juan José Rodas Mansilla). Si no existe se usa `scripts/lib/stats_fallback.sh` (`docker stats`). Si lo aportan, debe escribir `stats.csv` con las columnas del respaldo o ajustar `summarize.py`.
- Dockerfiles `services/<lang>/Dockerfile` con contexto en la raiz, imagen `ticketera/eventos-<lang>:1.0.0`, puerto 50051, variables `GRPC_PORT` y `EVENTOS_PATH`.

## 7. Como interpretar errores

- `runs.csv` separa `total` de `ok`; la tasa de errores se calcula por estado RPC (`status_codes`).
- En el piloto de .NET (10 s, **no oficial**) ghz reporto 0.1-0.4 % de `Unavailable ... use of closed network connection` y 1 `Canceled`: coincide con llamadas en vuelo al cerrar el generador al terminar la ventana (~ del orden de la concurrencia). Hay que verificarlo con los datos oficiales; si el numero de errores crece con la duracion, es error real del servicio.
- `loadgen_saturated=True` (CPU del generador >= 90 % de su limite): la corrida mide al generador, no al servicio. En los pilotos (no oficiales): con `LOADGEN_CPUS=2` el generador se saturo con .NET (generador ~190 % y servicio ~85 % de CPU). Con 4 alcanza para .NET y Java, pero no para Go ni Rust: 21 de 48 corridas saturadas, y el orden entre ambos sale invertido (Go 23 418 y Rust 22 417 RPS). Con 8 no se saturo ninguna de las repetidas (Rust 39 425 y Go 31 084 RPS), y con 10 casi no cambia. Por eso la corrida oficial usa 8. La maquina necesita al menos 8 CPU (Docker rechaza un limite mayor que los disponibles) y conviene que tenga 9 o mas, para que el servicio no comparta nucleo con el generador.
- `FAILED` con "timeout esperando SERVING": ver `service.log` y `last_probe.txt`.

## 8. .NET: JIT, GC y runtime (aporte para el analisis)

- JIT: el codigo IL se compila en tiempo de ejecucion; el arranque en frio es mas lento (piloto: ~1.8-2.2 s hasta `SERVING`) y las primeras solicitudes son mas lentas hasta que el JIT escalonado (tiered compilation + PGO dinamico) recompila las rutas calientes. Por eso el calentamiento de 30 s es relevante.
- GC: Workstation GC (`DOTNET_gcServer=0`) con recoleccion concurrente en segundo plano, que es el valor por defecto; con 1 vCPU el heap es chico (piloto: ~21 MiB en reposo, ~36 MiB bajo carga). Las pausas de GC aparecen en las colas de latencia (p99).
- Runtime: imagen "chiseled" (sin shell ni gestor de paquetes, usuario no root 1654); ~161 MB incluyendo el runtime ASP.NET. Kestrel con HTTP/2 y Grpc.AspNetCore asignan por solicitud mensajes protobuf; no se usan caches de respuesta.
- Estas observaciones del piloto son orientativas; las cifras del reporte salen solo de `results/raw`.

## 9. Pendientes visibles

- AppHost/ServiceDefaults de Aspire: no son necesarios, confirmado por el auxiliar (`docs/adr/0002-aspire-apphost.md`). Dudas abiertas: `docs/adr/0003-dudas-abiertas.md`.
- Corrida oficial completa: ejecutada el 10/12/2026 (48 corridas validas, ver `docs/resultados.md`).
- Recomendacion para Inventario cerrada (Go): `docs/adr/0004-lenguaje-inventario.md`.
- Ensayos de troubleshooting (cambio de limites, latencia inyectada, health roto) no ejecutados; deben hacerse sin escribir en `results/raw` (usar `--mode pilot`).
