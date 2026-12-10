# Reporte técnico: el servicio de eventos en Go, Rust, .NET y Java

> **Estado: resultados de la corrida oficial del 10/12/2026** (48 corridas, 48 válidas, commit `702502b`). El equipo recomienda **Go** para Inventario (sección 5). La metodología, las hipótesis y los pesos se escribieron antes de medir. Ninguna cifra de este reporte sale de otra fuente que `results/raw`.

## Índice

1. [Introducción](#1-introducción)
2. [Metodología](#2-metodología)
3. [Resultados](#3-resultados)
4. [Análisis por runtime](#4-análisis-por-runtime)
5. [Recomendación para Inventario](#5-recomendación-para-inventario)
6. [Limitaciones y trabajo futuro](#6-limitaciones-y-trabajo-futuro)
7. [Conclusiones](#7-conclusiones)
8. [Anexo: archivos de datos y fuentes](#8-anexo-archivos-de-datos-y-fuentes)

## 1. Introducción

La ticketera debe responder en milisegundos cuando miles de personas consultan el mismo evento a la vez. El lenguaje y la imagen de cada servicio son decisiones de arquitectura, y este reporte las toma con datos propios.

Se implementó el mismo servicio gRPC de consulta de eventos en Go, Rust, .NET 8 y Spring Boot (Java). Cada implementación se empaquetó en un contenedor limitado a 1 vCPU y 512 MiB y se midió con dos escenarios de carga: una carga constante con ghz y una venta flash con k6. Se comparan latencia (p50, p95, p99), throughput, errores, CPU y memoria en reposo y bajo carga, tiempo de arranque y tamaño de imagen. Al final se recomienda un lenguaje para el servicio de Inventario.

## 2. Metodología

Los detalles operativos están en [metodologia.md](metodologia.md). Las definiciones exactas de cada métrica, en [results/README.md](../results/README.md).

### 2.1 Servicio medido

- **Contrato único:** [proto/evento.proto](../proto/evento.proto), servicio `ticketera.v1.EventoService` con `ObtenerEvento` (un evento por ID) y `ListarEventos` (los primeros 50, en orden). Detalle en [contrato.md](contrato.md).
- **Mismos datos:** `data/eventos.json`, 1 000 eventos. Su SHA-256 se verifica antes de cada batería.
- **Misma lógica:** los datos se cargan al arrancar en un índice por ID y una lista ordenada. Cada solicitud arma un mensaje nuevo, sin cachés de respuestas ni logs por solicitud. La salud (`grpc.health.v1.Health`) pasa a `SERVING` al terminar la carga.
- **Equivalencia comprobada:** `tests/equivalencia/probar.sh` (12 casos) y `postman/flujo.sh` (10 casos) pasan en los cuatro. Las diferencias conocidas son textos de error y la salud de servicios desconocidos, y están fuera del camino medido (README de cada servicio).

### 2.2 Entorno

- Una sola máquina con Docker Compose: Intel Core i5-1135G7 a 2.40 GHz, 8 CPU y 3 799 MB de RAM visibles en WSL2 (kernel 6.18.58.1), Docker 29.9.1 (`results/processed/condiciones.json`). Las corridas se hicieron el 10/12/2026 entre las 14:39 y las 16:07 UTC, sin otros contenedores activos.
- **Límites del servicio:** `cpus: 1.0`, `mem_limit: 512m` y `memswap_limit: 512m`, sin swap. El orquestador aborta la corrida si `docker inspect` no muestra esos valores, y los guarda en `manifest.json`.
- **Un servicio a la vez.** El generador corre en otro contenedor de la misma máquina y red, con su propio límite de CPU (`LOADGEN_CPUS=8`, ver 2.6).

### 2.3 Versiones

| Implementación | Compilador o runtime | Bibliotecas gRPC | Imagen final (usuario) |
|---|---|---|---|
| Go | Go 1.26.11 | grpc-go 1.80.0 | `distroless/static-debian13:nonroot` (65532) |
| Rust | Rust 1.96.0 | tonic 0.14.9, tokio 1.54.1 | `distroless/cc-debian13:nonroot` (65532) |
| .NET | SDK 8.0.404, ASP.NET Core 8.0.11 | Grpc.AspNetCore 2.67.0 | `aspnet:8.0.11-jammy-chiseled` (1654) |
| Java | Temurin 21.0.10 | Spring Boot 4.2.0, spring-grpc 1.1.2, grpc-java 1.84.1 | `distroless/java21-debian12:nonroot` (65532) |

| Herramienta | Versión |
|---|---|
| ghz | v0.120.0, en `ticketera/loadgen:1.0.0` |
| k6 | 2.4.0 (`grafana/k6:2.4.0`, fijada por digest) |
| Recolector y procesamiento | Python 3, solo biblioteca estándar |

Las imágenes base van fijadas por digest o versión exacta; ninguna usa `latest`. Configuración de runtime que influye en las mediciones:

| Implementación | Configuración | Fuente |
|---|---|---|
| Go | Con 1 vCPU, `GOMAXPROCS` vale 2 (valor por defecto) | [services/go/README.md](../services/go/README.md) |
| Rust | Tokio usa 1 hilo de trabajo (valor por defecto) | [services/rust/README.md](../services/rust/README.md) |
| .NET | `DOTNET_gcServer=0` (GC de estación de trabajo), `DOTNET_TieredPGO=1` | `services/dotnet/Dockerfile`, [metodologia.md §8](metodologia.md) |
| Java | `-XX:+UseSerialGC -XX:MaxRAMPercentage=60 -XX:+ExitOnOutOfMemoryError` | [services/java/README.md](../services/java/README.md) |

### 2.4 Escenarios de carga

| | Carga constante | Venta flash |
|---|---|---|
| Herramienta | ghz | k6 con su módulo gRPC |
| Carga | 100 solicitudes concurrentes sobre 10 conexiones, sin límite de RPS | Rampa de 0 a 500 VUs, sin meseta; una conexión por VU y sin pausa |
| Medición | 60 s | 60 s (la rampa) |
| Calentamiento | 30 s aparte, no se mide | 30 s con la misma rampa comprimida, no se mide |
| Timeout por llamada | 5 s | 5 s |

Se miden los dos RPC por separado. `obtener` recorre los 1 000 IDs en orden circular y `listar` envía una solicitud vacía. En total son 4 lenguajes × 2 RPC × 2 escenarios × 3 repeticiones = 48 corridas.

100 solicitudes concurrentes y 500 VUs no son cargas equivalentes ([ADR 0003](adr/0003-dudas-abiertas.md)). Por eso solo se comparan lenguajes dentro del mismo RPC y escenario.

### 2.5 Ciclo de cada corrida

1. Estado limpio y contenedor nuevo: cada repetición arranca en frío.
2. Verificación de límites.
3. Arranque hasta la primera respuesta `SERVING`, con reloj monotónico y sondeo cada 0.1 s, sin build ni pull.
4. Reposo de 15 s.
5. Calentamiento.
6. Medición.
7. Se guardan los crudos y `manifest.json`.

Una corrida fallida se conserva con su motivo, y el reintento crea `run-N-retry-K`. La CPU y la memoria se muestrean cada segundo por la API de Docker y se separan por fase (reposo, calentamiento y medición) con marcas de tiempo.

### 2.6 Métricas y agregación

| Métrica | Origen | Qué representa |
|---|---|---|
| p50, p95, p99 | `ghz.json.gz`, `k6-summary.json` | Latencia de las solicitudes de la ventana de medición |
| RPS exitoso y total | ídem | Solicitudes OK, y todas las terminadas, entre la duración de la medición |
| Tasa de errores | ídem | (denominador − OK) / denominador, por código gRPC |
| CPU y memoria | `resources.json` | Media y máximo por fase; 100 % = 1 vCPU; memoria sin caché inactiva, como `docker stats` |
| Arranque | `manifest.json` | Segundos desde `docker start` hasta `SERVING` |
| Imagen | `image.json` | MiB sin comprimir de la etiqueta exacta |

Cada valor reportado es la **mediana de las 3 corridas válidas, con mínimo y máximo**. La mediana de los p95 de cada corrida no es el p95 de todas las solicitudes juntas.

**Validez:**

- **Generador saturado.** Una corrida se marca si el generador supera el 90 % de su límite de CPU, porque entonces mide al generador. En el piloto (no oficial, 10 s de medición) pasó con 4 CPU en 21 de 48 corridas, todas de Go y Rust. Con 8 CPU no pasó en ninguna de 8 corridas de Go y Rust, y Rust en carga constante subió de ~22 400 a ~39 400 RPS. Se reproduce con `LOADGEN_CPUS=4 make pilot` y `LOADGEN_CPUS=8 make pilot`. La corrida oficial usó `LOADGEN_CPUS=8` y **ninguna de las 48 corridas saturó el generador**. La máquina tiene 8 CPU, así que generador y servicio compartieron núcleos (sección 6).
- **Servicio al límite.** Se marca la corrida si la CPU media del servicio llega a ≥ 90 % de 1 vCPU, o si su memoria máxima llega a ≥ 90 % de 512 MiB.
- **Errores de fin de ventana de ghz.** Al vencer `-z`, ghz corta las llamadas en vuelo (como mucho, la concurrencia). Se cuentan aparte y no se restan. En la corrida oficial, 2 solicitudes más (una de .NET y una de Rust, entre más de 27 millones en total) fallaron con `transport is closing`. La de .NET ocurrió en el último milisegundo de la ventana; la de Rust no se puede fechar (sección 6), y su servicio no registró ningún error.

### 2.7 Cómo reproducir

```bash
make build
LOADGEN_CPUS=8 make benchmark                 # results/raw + results/processed (summarize.py)
python3 scripts/procesar.py                   # results/processed: corridas, agregado, tramos, tablas.md
python3 scripts/graficas.py                   # results/charts: 9 SVG
```

## 3. Resultados

Cada celda es la mediana de 3 corridas, con mínimo y máximo entre corchetes. Las tablas se copian de [results/processed/tablas.md](../results/processed/tablas.md), que genera `scripts/procesar.py`; si difieren, vale la generada. En las gráficas, la barra es la mediana y la línea va del mínimo al máximo. Cada panel tiene su propia escala.

### 3.1 Latencia, throughput y errores

#### obtener, carga constante

| Lenguaje | n | p50 ms | p95 ms | p99 ms | RPS exitoso | RPS total | Errores % | CPU carga % | Mem. carga MiB | CPU generador % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Go | 3 | 2.77 [2.71–3.19] | 13.4 [13.2–15.1] | 25.6 [25.1–27.6] | 17 103 [15 436–17 372] | 17 105 [15 436–17 372] | 0.00 [0.00–0.01] | 100.8 [99.4–101.3] | 8.9 [8.7–11.0] | 456.5 [454.6–461.7] |
| Rust | 3 | 3.54 [3.45–3.63] | 8.29 [7.99–8.68] | 12.3 [11.8–13.0] | 17 770 [17 296–18 082] | 17 771 [17 297–18 083] | 0.00 [0.00–0.00] | 86.0 [85.7–86.1] | 4.8 [4.5–5.9] | 560.8 [559.2–563.4] |
| .NET | 3 | 3.20 [3.17–3.36] | 7.79 [7.76–8.48] | 12.3 [11.6–13.3] | 17 851 [16 691–17 869] | 17 853 [16 692–17 869] | 0.00 [0.00–0.01] | 89.1 [88.3–89.7] | 44.4 [44.1–48.1] | 538.7 [538.4–540.2] |
| Java | 3 | 4.86 [4.80–5.17] | 44.0 [42.7–45.2] | 64.6 [60.2–68.0] | 9 460 [8 917–9 626] | 9 461 [8 919–9 627] | 0.02 [0.00–0.02] | 100.2 [100.0–100.6] | 159.2 [150.9–164.0] | 232.1 [228.5–236.7] |

#### obtener, venta flash

| Lenguaje | n | p50 ms | p95 ms | p99 ms | RPS exitoso | RPS total | Errores % | CPU carga % | Mem. carga MiB | CPU generador % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Go | 3 | 13.7 [13.4–15.8] | 62.2 [61.4–72.7] | 87.7 [82.6–101.9] | 11 917 [10 164–11 941] | 11 917 [10 164–11 941] | 0.00 [0.00–0.00] | 99.7 [99.3–100.2] | 51.5 [51.1–52.5] | 492.8 [486.9–496.9] |
| Rust | 3 | 19.5 [19.0–19.8] | 63.0 [59.0–63.5] | 94.1 [86.6–99.8] | 10 480 [10 339–10 488] | 10 480 [10 339–10 488] | 0.00 [0.00–0.00] | 97.0 [95.8–98.2] | 25.8 [25.8–26.4] | 518.1 [507.4–518.3] |
| .NET | 3 | 18.9 [18.2–18.9] | 65.1 [63.1–66.7] | 85.2 [82.3–88.5] | 9 842 [9 747–9 870] | 9 842 [9 747–9 870] | 0.00 [0.00–0.00] | 100.3 [99.6–100.4] | 72.5 [66.7–82.0] | 455.0 [454.6–458.1] |
| Java | 3 | 41.8 [41.5–42.3] | 92.7 [91.8–93.7] | 126.5 [119.5–127.2] | 5 535 [5 455–5 536] | 5 535 [5 455–5 536] | 0.00 [0.00–0.00] | 99.8 [99.6–100.2] | 148.3 [146.0–154.9] | 250.3 [249.1–252.3] |

#### listar, carga constante

| Lenguaje | n | p50 ms | p95 ms | p99 ms | RPS exitoso | RPS total | Errores % | CPU carga % | Mem. carga MiB | CPU generador % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Go | 3 | 8.65 [8.05–9.59] | 23.4 [21.1–25.4] | 32.9 [29.2–34.7] | 7 377 [6 804–8 083] | 7 377 [6 804–8 084] | 0.00 [0.00–0.01] | 100.7 [99.9–101.4] | 9.2 [9.2–9.3] | 564.1 [562.7–580.9] |
| Rust | 3 | 8.75 [8.70–8.83] | 20.3 [20.2–20.4] | 27.8 [27.5–28.0] | 8 136 [8 084–8 188] | 8 136 [8 084–8 188] | 0.00 [0.00–0.01] | 86.2 [85.9–86.2] | 4.8 [4.6–5.0] | 627.0 [625.3–627.7] |
| .NET | 3 | 8.88 [8.85–9.26] | 19.8 [19.7–21.0] | 27.3 [26.9–28.7] | 7 893 [7 589–7 931] | 7 894 [7 590–7 933] | 0.01 [0.01–0.02] | 91.5 [90.9–91.9] | 45.4 [43.7–46.4] | 612.5 [604.8–613.5] |
| Java | 3 | 9.89 [9.80–9.92] | 47.5 [46.7–50.7] | 67.8 [65.9–68.7] | 5 372 [5 190–5 434] | 5 372 [5 192–5 436] | 0.03 [0.01–0.03] | 101.3 [100.8–101.6] | 143.2 [141.1–146.4] | 350.9 [333.6–355.0] |

#### listar, venta flash

| Lenguaje | n | p50 ms | p95 ms | p99 ms | RPS exitoso | RPS total | Errores % | CPU carga % | Mem. carga MiB | CPU generador % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Go | 3 | 21.7 [21.5–26.6] | 84.4 [83.4–108.3] | 116.4 [107.1–164.0] | 7 731 [6 195–7 854] | 7 731 [6 195–7 854] | 0.00 [0.00–0.00] | 100.4 [99.7–101.5] | 44.9 [44.5–45.1] | 412.9 [412.4–419.7] |
| Rust | 3 | 31.7 [31.3–35.0] | 126.3 [85.8–127.2] | 181.3 [107.4–182.6] | 6 494 [6 440–6 515] | 6 494 [6 440–6 515] | 0.00 [0.00–0.00] | 100.3 [98.6–100.7] | 28.0 [27.7–28.4] | 405.1 [400.6–408.7] |
| .NET | 3 | 30.4 [29.6–30.6] | 82.4 [81.0–83.0] | 106.6 [103.5–110.1] | 6 912 [6 875–6 965] | 6 912 [6 875–6 965] | 0.00 [0.00–0.00] | 100.0 [99.4–100.3] | 70.8 [67.7–71.7] | 378.2 [376.3–389.1] |
| Java | 3 | 61.3 [61.3–62.0] | 130.8 [130.3–133.9] | 167.2 [164.7–176.5] | 4 013 [3 987–4 028] | 4 013 [3 987–4 028] | 0.00 [0.00–0.00] | 98.9 [97.5–100.8] | 261.3 [246.6–262.6] | 231.2 [228.6–233.2] |

![Latencia p50, p95 y p99 por lenguaje](../results/charts/latencia.svg)

- **Carga constante:** Rust, .NET y Go quedan cerca en throughput (17 103 a 17 851 RPS en obtener; 7 377 a 8 136 en listar). Java llega a 9 460 y 5 372. En p99, Rust y .NET empatan en obtener (12.3 ms), Go tiene 25.6 ms y Java 64.6 ms.
- **Venta flash:** Go tiene el mayor throughput en los dos RPC. .NET tiene el menor p99 (85.2 ms en obtener y 106.6 ms en listar), seguido de Go. Java tiene el menor throughput en ambos y el peor p99 en obtener; en listar, el peor p99 mediano es el de Rust.
- **Dispersión:** el p99 de Rust en la venta flash de listar va de 107.4 a 182.6 ms entre repeticiones. Su mediana (181.3 ms) es la peor de ese grupo, pero con ese rango no es un resultado firme.

### 3.2 Throughput y errores en gráficas

![RPS exitoso por lenguaje](../results/charts/rps.svg)

![Tasa de errores por lenguaje](../results/charts/errores.svg)

La venta flash no tuvo ningún error. En carga constante la tasa máxima de una corrida fue 0.03 %, y corresponde a los cortes de fin de ventana de ghz (2.6).

### 3.3 CPU y memoria

![CPU del servicio bajo carga](../results/charts/cpu_carga.svg)

![Memoria máxima bajo carga](../results/charts/memoria_carga.svg)

![CPU y memoria en reposo](../results/charts/reposo.svg)

La CPU y la memoria bajo carga están en las tablas de 3.1, y las de reposo en la tabla de 3.4. Casi todas las corridas usan toda la vCPU; las excepciones son Rust (86 %) y .NET en obtener (89 %) en carga constante. Rust usa la menor memoria y Java la mayor.

### 3.4 Arranque, reposo e imagen

| Lenguaje | n | Arranque s | CPU reposo % | Mem. reposo MiB | Imagen MiB |
|---|---:|---:|---:|---:|---:|
| Go | 12 | 0.40 [0.36–0.52] | 0.00 [0.00–0.00] | 4.2 [3.5–4.5] | 15.9 [15.9–15.9] |
| Rust | 12 | 0.36 [0.31–0.44] | 0.00 [0.00–0.00] | 2.9 [2.1–3.9] | 33.6 [33.6–33.6] |
| .NET | 12 | 1.62 [1.58–1.72] | 0.07 [0.06–0.09] | 21.9 [21.4–25.9] | 106.7 [106.7–106.7] |
| Java | 12 | 4.08 [4.00–4.14] | 0.18 [0.17–1.8] | 112.5 [107.3–119.2] | 214.6 [214.6–214.6] |

![Tiempo de arranque hasta SERVING](../results/charts/arranque.svg)

![Tamaño de imagen](../results/charts/imagen.svg)

### 3.5 Venta flash: latencia según los VUs activos

p95 en ms para obtener:

| Lenguaje | 1-100 | 101-200 | 201-300 | 301-400 | 401-500 |
|---|---:|---:|---:|---:|---:|
| Go | 14.5 | 35.6 | 51.6 | 66.5 | 83.7 |
| Rust | 10.5 | 24.0 | 41.5 | 66.8 | 91.4 |
| .NET | 13.7 | 34.4 | 53.9 | 63.8 | 81.2 |
| Java | 33.9 | 51.4 | 73.2 | 93.7 | 116.1 |

p95 en ms para listar:

| Lenguaje | 1-100 | 101-200 | 201-300 | 301-400 | 401-500 |
|---|---:|---:|---:|---:|---:|
| Go | 28.3 | 58.3 | 72.2 | 87.3 | 108.9 |
| Rust | 15.4 | 34.5 | 62.8 | 123.8 | 179.8 |
| .NET | 24.1 | 49.0 | 68.6 | 82.4 | 101.4 |
| Java | 49.2 | 70.5 | 93.8 | 128.8 | 165.4 |

![p95 por tramo de VUs](../results/charts/flash_tramos.svg)

## 4. Análisis por runtime

Los factores de esta sección son **hipótesis**, escritas antes de medir. No se midieron pausas de GC ni compilaciones JIT, así que ninguna relación de causa queda comprobada. La columna de evidencia dice si los datos coinciden con lo esperado.

Una señal medida ayuda a contrastarlas: `carga_cpu_limitado_pct` en `corridas.csv`, el porcentaje de periodos de 100 ms en que la cuota de 1 vCPU frenó al contenedor. Con 1 vCPU, el kernel da al contenedor 100 ms de CPU por cada periodo de 100 ms. Si varios hilos la gastan antes de tiempo, el contenedor espera hasta el periodo siguiente, y esa espera aparece en la cola de latencia.

Bases: README de Go y de Rust (Jorge Manuel Atz Muñoz), [metodologia.md §8](metodologia.md) para .NET (Isaac Mahanaim Loarca Bautista) y README de Java (Juan José Rodas Mansilla).

### 4.1 Go

| Factor | Hipótesis y qué se esperaría ver | Evidencia |
|---|---|---|
| Binario nativo estático | Sin JIT ni carga de runtime: arranque bajo 0.5 s y la imagen más chica | **Coincide.** Arranque 0.40 s y la imagen más chica (15.9 MiB) |
| GC concurrente, no generacional | Pausas cortas, pero el marcado gasta CPU y cada solicitud asigna memoria: más CPU por solicitud que Rust y un p99 sin saltos grandes | **Coincide en parte.** En carga constante gasta más CPU por solicitud que Rust (59 contra 48 µs en obtener); en la venta flash gasta menos (84 contra 93 µs) |
| `GOMAXPROCS` 2 con cuota de 1 vCPU | Dos hilos gastan la cuota antes de que termine el periodo: `carga_cpu_limitado_pct` alto cuando la CPU se acerca a 100 %, con el p99 subiendo a la par | **Coincide.** Frenado en 86 a 98 % de los periodos; en carga constante de obtener su p99 duplica al de Rust (25.6 contra 12.3 ms) |

### 4.2 Rust

| Factor | Hipótesis y qué se esperaría ver | Evidencia |
|---|---|---|
| Binario nativo, sin GC | La memoria se libera al salir de alcance: la menor memoria y ninguna pausa propia en la cola | **Coincide en memoria** (5 MiB en carga constante, 31 MiB en flash, la menor). **No en la cola:** en la venta flash de listar tiene el p99 mediano más alto, con mucha dispersión |
| Tokio con 1 hilo de trabajo | No compite consigo mismo por la cuota: `carga_cpu_limitado_pct` cerca de 0 y la menor CPU por solicitud | **Coincide en el freno** (0 a 1.5 % de periodos). La menor CPU por solicitud solo en carga constante |
| Imagen `cc` (con libc) | Un poco mayor que la `static` de Go | **Coincide**, aunque es el doble: 33.6 contra 15.9 MiB |

### 4.3 .NET

| Factor | Hipótesis y qué se esperaría ver | Evidencia |
|---|---|---|
| JIT escalonado y PGO dinámico | Arranque de 1 a 2 s y primeras solicitudes lentas. Tras 30 s de calentamiento, el código caliente ya está recompilado: throughput estable entre repeticiones | **Coincide en el arranque** (1.62 s) y en la estabilidad (RPS en carga constante varía 7 % o menos entre repeticiones). La lentitud de las primeras solicitudes no se midió |
| GC generacional de estación de trabajo | Pausas cortas de la generación joven en el p99; memoria intermedia entre los nativos y Java | **Coincide en memoria:** máximo de 47 MiB en carga constante y 81 MiB en flash, entre los nativos y Java (en flash, parecido a Go). Las pausas no se midieron |
| Pool de hilos que crece por pasos | En la rampa, si los hilos crecen más lento que los VUs, el p95 salta en algún tramo en vez de crecer parejo | **No se observó.** El p95 crece de forma pareja con los VUs (obtener: 13.7, 34.4, 53.9, 63.8, 81.2 ms). El servicio no hace llamadas bloqueantes |
| Runtime de ASP.NET Core en la imagen | Imagen de unos 100 MiB | **Coincide:** 106.7 MiB |

### 4.4 Java

| Factor | Hipótesis y qué se esperaría ver | Evidencia |
|---|---|---|
| JVM y contexto de Spring | Carga de clases e inicialización de beans: el arranque más lento y la mayor memoria en reposo (heap, metaspace, code cache) | **Coincide.** Arranque 4.08 s y 112.5 MiB en reposo, los mayores |
| JIT C1/C2 escalonado | Si 30 s de calentamiento no bastan, el primer tramo de VUs de la venta flash es más lento que el segundo | **No se observó:** el primer tramo de VUs es más rápido que el segundo (obtener: 33.9 contra 51.4 ms) |
| SerialGC | Pausas de un solo hilo que detienen todo: saltos en el p99 | **Compatible, sin comprobar.** p99 más alto en carga constante (64.6 y 67.8 ms), pero también está frenado en 99 % de los periodos, y no se separó una causa de la otra |
| JVM completa en la imagen | La imagen más grande | **Coincide:** 214.6 MiB |

La CPU por solicitud se obtiene dividiendo la mediana de CPU entre la mediana de RPS de cada grupo. El porcentaje de periodos frenados es la mediana de `carga_cpu_limitado_pct` en [corridas.csv](../results/processed/corridas.csv).

Para comprobar las hipótesis de GC y JIT habría que registrar sus eventos durante la medición: `GODEBUG=gctrace=1` en Go, `-Xlog:gc*` y `-Xlog:jit*` en Java, y `dotnet-counters` en .NET. No se hizo, para no alterar lo medido; queda en la sección 6.

## 5. Recomendación para Inventario

**Recomendamos Go**, con 92.3 puntos de 100. Los criterios, pesos y método se fijaron antes de la corrida oficial en el [ADR 0004](adr/0004-lenguaje-inventario.md).

Puntaje total. Los criterios medidos suman 65 puntos; mantenibilidad y operabilidad, 35, según el voto de los tres integrantes:

| Criterio (peso) | Go | Rust | .NET | Java |
|---|---:|---:|---:|---:|
| C1 p99 en venta flash (25) | 23.6 | 18.7 | 25.0 | 16.4 |
| C2 throughput en carga constante (15) | 14.0 | 15.0 | 14.8 | 8.9 |
| C3 memoria (10) | 5.8 | 10.0 | 1.9 | 0.6 |
| C4 arranque (10) | 9.0 | 10.0 | 2.2 | 0.9 |
| C5 imagen (5) | 5.0 | 2.4 | 0.7 | 0.4 |
| *Subtotal medido (65)* | *57.3* | *56.0* | *44.6* | *27.2* |
| C6 mantenibilidad (25) | 25.0 | 23.3 | 16.7 | 8.3 |
| C7 operabilidad (10) | 10.0 | 9.3 | 6.7 | 3.3 |
| **Total (100)** | **92.3** | **88.7** | **67.9** | **38.9** |

Por qué Go:

- Encabeza el puntaje medido, con el mayor throughput en la venta flash y un p99 cercano al de .NET.
- Tiene la imagen más chica, y arranque y memoria muy por debajo de .NET y Java.
- Es el mejor puntuado por el equipo: los tres le dieron 5 de 5.

Qué tan firme es:

- El orden no cambia al mover 10 puntos entre lo medido y el juicio del equipo, ni al usar la mediana de los votos en vez del promedio.
- **Rust es la alternativa más cercana** (88.7). En lo medido los separan solo 1.3 puntos, y buena parte de su desventaja en latencia viene del grupo con más dispersión (listar en venta flash).
- Mantenibilidad y operabilidad son juicio del equipo, no mediciones, y se votaron con los resultados ya a la vista.
- El benchmark solo mide lecturas en memoria. No prueba las transacciones que Inventario necesita (sección 6).

## 6. Limitaciones y trabajo futuro

**Lo que este benchmark no prueba:**

- **Solo lecturas en memoria.** Inventario escribe: reserva y libera asientos, usa transacciones y debe evitar la sobreventa cuando muchos intentan comprar el mismo asiento. Nada de eso se midió. El costo de la base de datos, de los bloqueos y de la consistencia puede pesar más que la diferencia entre runtimes.
- **El generador comparte la máquina** con el servicio: el mismo kernel, la misma red virtual y la misma caché. Un generador sin CPU suficiente mide al generador (2.6).
- **8 CPU para todo.** El generador tenía un límite de 8 CPU en una máquina de 8, así que competía con el servicio. No se saturó, pero Rust en carga constante usó solo 86 % de su vCPU: su throughput ahí puede ser una cota inferior.
- **Percentiles de ghz con tope de muestras.** ghz guarda como máximo 1 000 000 de solicitudes para calcular percentiles. En 8 corridas de obtener en carga constante (Go, Rust y .NET) hubo más, hasta 1 085 068, y las últimas quedaron fuera de p50, p95 y p99. El RPS y los errores sí cuentan todas.
- **Corridas cortas y pocas.** 60 s de medición y 3 repeticiones por grupo: no muestran fugas de memoria, crecimiento del heap ni el comportamiento tras horas de uso.
- **Configuración por defecto de cada runtime** (`GOMAXPROCS` 2, Tokio con 1 hilo, GC de cada plataforma), salvo lo listado en 2.3. Ajustarlos podría cambiar el orden.
- **Sin TLS ni autenticación** en el camino medido: con TLS y JWT, cada solicitud cuesta más CPU.
- **Fuera de alcance:** imagen nativa de GraalVM para Java (opcional) y AppHost de Aspire, que el auxiliar confirmó como no necesario ([ADR 0002](adr/0002-aspire-apphost.md)).

**Pruebas futuras para decidir Inventario con más certeza:**

1. Reservas contra PostgreSQL, con contención sobre el mismo asiento, idempotencia y verificación de que no hay sobreventa.
2. Corridas largas (30 min o más) con los eventos de GC y JIT registrados.
3. Generador en otra máquina (por ejemplo, la e2-medium opcional del enunciado).
4. Java nativo con GraalVM, y `GOMAXPROCS=1` en Go, para separar el efecto del runtime del de su configuración.

## 7. Conclusiones

1. **Las cuatro implementaciones soportaron ambos escenarios** con 1 vCPU y 512 MiB, sin errores en la venta flash y con 0.03 % o menos en carga constante, atribuibles al cierre del generador (3.2).
2. **Go, Rust y .NET rinden de forma parecida** en carga constante. Ninguno gana en todas las métricas: Rust en memoria y arranque, Go en imagen y throughput en venta flash, .NET en p99 en venta flash (3.1 y 3.4).
3. **Java queda atrás con esta configuración:** cerca de la mitad del throughput en obtener, y el mayor arranque, memoria e imagen (3.1 y 3.4). No se probaron GraalVM ni otro recolector de basura.
4. **El límite de CPU explica parte de la cola de latencia:** los runtimes con varios hilos pasan gran parte del tiempo frenados por la cuota (sección 4). Es una asociación observada, no una causa comprobada.
5. **Para Inventario recomendamos Go** (92.3 de 100, sección 5). Antes de construirlo hay que probar reservas concurrentes contra una base de datos.

## 8. Anexo: archivos de datos y fuentes

| Ruta | Contenido |
|---|---|
| `results/raw/<lenguaje>/<rpc>/<escenario>/run-<n>/` | Crudos de cada corrida: `manifest.json`, `ghz.json.gz` o `k6-summary.json`, `k6-generador.json` y `k6-raw.csv.gz`, `stats.csv`, `resources.json`, `image.json`, `phases.csv`, logs y `status` |
| `results/processed/` | `corridas.csv` (una fila por corrida, también las no válidas), `agregado.csv`, `tramos.csv`, `condiciones.json`, `tablas.md`; `runs.csv` y `summary.csv` de `summarize.py` |
| `results/charts/*.svg` | Gráficas. El SVG es texto: es a la vez la imagen y su fuente editable, y se regenera con `scripts/graficas.py` |
| `scripts/`, `benchmarks/` | Orquestador, escenarios de ghz y k6, recolector y procesamiento |
| `docs/` | Contrato, metodología, este reporte y ADRs |
