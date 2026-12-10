# Resultados procesados

Generado por `scripts/procesar.py`; no editar a mano.

- Fuente: `results/raw` (modo: official; commit 702502b).
- Máquina: 11th Gen Intel(R) Core(TM) i5-1135G7 @ 2.40GHz, 8 CPU, 3799 MB, kernel 6.18.58.1-microsoft-standard-WSL2, Docker 29.9.1.
- Servicio: 1 vCPU y 512 MiB sin swap, arranque en frío en cada corrida.
- Carga constante: ghz, 100 solicitudes concurrentes en 10 conexiones, 60 s de medición tras 30 s de calentamiento. Venta flash: k6, rampa de 0 a 500 VUs en 60 s tras 30 s de calentamiento. Reposo: 15 s.
- Generador de carga: 8 CPU, en la misma máquina.
- Corridas: 48 (48 válidas). Celdas: mediana [mínimo–máximo] de las corridas válidas; n = corridas.
- RPS exitoso = solicitudes OK / duración de la medición. Errores % = (denominador − OK) / denominador; el denominador son las solicitudes terminadas en la ventana (ghz) o los intentos (k6, incluye fallos de conexión). Los errores de fin de ventana de ghz se cuentan y se listan en los avisos.

## obtener · carga constante (ghz)

| Lenguaje | n | p50 ms | p95 ms | p99 ms | RPS exitoso | RPS total | Errores % | CPU carga % | Mem. carga MiB | CPU generador % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Go | 3 | 2.77 [2.71–3.19] | 13.4 [13.2–15.1] | 25.6 [25.1–27.6] | 17 103 [15 436–17 372] | 17 105 [15 436–17 372] | 0.00 [0.00–0.01] | 100.8 [99.4–101.3] | 8.9 [8.7–11.0] | 456.5 [454.6–461.7] |
| Rust | 3 | 3.54 [3.45–3.63] | 8.29 [7.99–8.68] | 12.3 [11.8–13.0] | 17 770 [17 296–18 082] | 17 771 [17 297–18 083] | 0.00 [0.00–0.00] | 86.0 [85.7–86.1] | 4.8 [4.5–5.9] | 560.8 [559.2–563.4] |
| .NET | 3 | 3.20 [3.17–3.36] | 7.79 [7.76–8.48] | 12.3 [11.6–13.3] | 17 851 [16 691–17 869] | 17 853 [16 692–17 869] | 0.00 [0.00–0.01] | 89.1 [88.3–89.7] | 44.4 [44.1–48.1] | 538.7 [538.4–540.2] |
| Java | 3 | 4.86 [4.80–5.17] | 44.0 [42.7–45.2] | 64.6 [60.2–68.0] | 9 460 [8 917–9 626] | 9 461 [8 919–9 627] | 0.02 [0.00–0.02] | 100.2 [100.0–100.6] | 159.2 [150.9–164.0] | 232.1 [228.5–236.7] |

Avisos: Go r1: servicio al límite de CPU; 100 errores de fin de ventana (ghz -z); Go r2: servicio al límite de CPU; 11 errores de fin de ventana (ghz -z); Go r3: servicio al límite de CPU; 27 errores de fin de ventana (ghz -z); Rust r1: 45 errores de fin de ventana (ghz -z); Rust r2: 25 errores de fin de ventana (ghz -z); Rust r3: 42 errores de fin de ventana (ghz -z); .NET r1: 100 errores de fin de ventana (ghz -z); .NET r2: 44 errores de fin de ventana (ghz -z); .NET r3: 3 errores de fin de ventana (ghz -z); Java r1: servicio al límite de CPU; 100 errores de fin de ventana (ghz -z); Java r2: servicio al límite de CPU; 100 errores de fin de ventana (ghz -z); Java r3: servicio al límite de CPU; 25 errores de fin de ventana (ghz -z).

## obtener · venta flash (k6)

| Lenguaje | n | p50 ms | p95 ms | p99 ms | RPS exitoso | RPS total | Errores % | CPU carga % | Mem. carga MiB | CPU generador % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Go | 3 | 13.7 [13.4–15.8] | 62.2 [61.4–72.7] | 87.7 [82.6–101.9] | 11 917 [10 164–11 941] | 11 917 [10 164–11 941] | 0.00 [0.00–0.00] | 99.7 [99.3–100.2] | 51.5 [51.1–52.5] | 492.8 [486.9–496.9] |
| Rust | 3 | 19.5 [19.0–19.8] | 63.0 [59.0–63.5] | 94.1 [86.6–99.8] | 10 480 [10 339–10 488] | 10 480 [10 339–10 488] | 0.00 [0.00–0.00] | 97.0 [95.8–98.2] | 25.8 [25.8–26.4] | 518.1 [507.4–518.3] |
| .NET | 3 | 18.9 [18.2–18.9] | 65.1 [63.1–66.7] | 85.2 [82.3–88.5] | 9 842 [9 747–9 870] | 9 842 [9 747–9 870] | 0.00 [0.00–0.00] | 100.3 [99.6–100.4] | 72.5 [66.7–82.0] | 455.0 [454.6–458.1] |
| Java | 3 | 41.8 [41.5–42.3] | 92.7 [91.8–93.7] | 126.5 [119.5–127.2] | 5 535 [5 455–5 536] | 5 535 [5 455–5 536] | 0.00 [0.00–0.00] | 99.8 [99.6–100.2] | 148.3 [146.0–154.9] | 250.3 [249.1–252.3] |

Avisos: Go r1: servicio al límite de CPU; Go r2: servicio al límite de CPU; Go r3: servicio al límite de CPU; Rust r1: servicio al límite de CPU; Rust r2: servicio al límite de CPU; Rust r3: servicio al límite de CPU; .NET r1: servicio al límite de CPU; .NET r2: servicio al límite de CPU; .NET r3: servicio al límite de CPU; Java r1: servicio al límite de CPU; Java r2: servicio al límite de CPU; Java r3: servicio al límite de CPU.

## listar · carga constante (ghz)

| Lenguaje | n | p50 ms | p95 ms | p99 ms | RPS exitoso | RPS total | Errores % | CPU carga % | Mem. carga MiB | CPU generador % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Go | 3 | 8.65 [8.05–9.59] | 23.4 [21.1–25.4] | 32.9 [29.2–34.7] | 7 377 [6 804–8 083] | 7 377 [6 804–8 084] | 0.00 [0.00–0.01] | 100.7 [99.9–101.4] | 9.2 [9.2–9.3] | 564.1 [562.7–580.9] |
| Rust | 3 | 8.75 [8.70–8.83] | 20.3 [20.2–20.4] | 27.8 [27.5–28.0] | 8 136 [8 084–8 188] | 8 136 [8 084–8 188] | 0.00 [0.00–0.01] | 86.2 [85.9–86.2] | 4.8 [4.6–5.0] | 627.0 [625.3–627.7] |
| .NET | 3 | 8.88 [8.85–9.26] | 19.8 [19.7–21.0] | 27.3 [26.9–28.7] | 7 893 [7 589–7 931] | 7 894 [7 590–7 933] | 0.01 [0.01–0.02] | 91.5 [90.9–91.9] | 45.4 [43.7–46.4] | 612.5 [604.8–613.5] |
| Java | 3 | 9.89 [9.80–9.92] | 47.5 [46.7–50.7] | 67.8 [65.9–68.7] | 5 372 [5 190–5 434] | 5 372 [5 192–5 436] | 0.03 [0.01–0.03] | 101.3 [100.8–101.6] | 143.2 [141.1–146.4] | 350.9 [333.6–355.0] |

Avisos: Go r1: servicio al límite de CPU; 11 errores de fin de ventana (ghz -z); Go r2: servicio al límite de CPU; 6 errores de fin de ventana (ghz -z); Go r3: servicio al límite de CPU; 29 errores de fin de ventana (ghz -z); Rust r1: 6 errores de fin de ventana (ghz -z); Rust r2: 15 errores de fin de ventana (ghz -z); Rust r3: 38 errores de fin de ventana (ghz -z); .NET r1: servicio al límite de CPU; 96 errores de fin de ventana (ghz -z); .NET r2: servicio al límite de CPU; 64 errores de fin de ventana (ghz -z); .NET r3: servicio al límite de CPU; 51 errores de fin de ventana (ghz -z); Java r1: servicio al límite de CPU; 100 errores de fin de ventana (ghz -z); Java r2: servicio al límite de CPU; 95 errores de fin de ventana (ghz -z); Java r3: servicio al límite de CPU; 43 errores de fin de ventana (ghz -z).

## listar · venta flash (k6)

| Lenguaje | n | p50 ms | p95 ms | p99 ms | RPS exitoso | RPS total | Errores % | CPU carga % | Mem. carga MiB | CPU generador % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Go | 3 | 21.7 [21.5–26.6] | 84.4 [83.4–108.3] | 116.4 [107.1–164.0] | 7 731 [6 195–7 854] | 7 731 [6 195–7 854] | 0.00 [0.00–0.00] | 100.4 [99.7–101.5] | 44.9 [44.5–45.1] | 412.9 [412.4–419.7] |
| Rust | 3 | 31.7 [31.3–35.0] | 126.3 [85.8–127.2] | 181.3 [107.4–182.6] | 6 494 [6 440–6 515] | 6 494 [6 440–6 515] | 0.00 [0.00–0.00] | 100.3 [98.6–100.7] | 28.0 [27.7–28.4] | 405.1 [400.6–408.7] |
| .NET | 3 | 30.4 [29.6–30.6] | 82.4 [81.0–83.0] | 106.6 [103.5–110.1] | 6 912 [6 875–6 965] | 6 912 [6 875–6 965] | 0.00 [0.00–0.00] | 100.0 [99.4–100.3] | 70.8 [67.7–71.7] | 378.2 [376.3–389.1] |
| Java | 3 | 61.3 [61.3–62.0] | 130.8 [130.3–133.9] | 167.2 [164.7–176.5] | 4 013 [3 987–4 028] | 4 013 [3 987–4 028] | 0.00 [0.00–0.00] | 98.9 [97.5–100.8] | 261.3 [246.6–262.6] | 231.2 [228.6–233.2] |

Avisos: Go r1: servicio al límite de CPU; Go r2: servicio al límite de CPU; Go r3: servicio al límite de CPU; Rust r1: servicio al límite de CPU; Rust r2: servicio al límite de CPU; Rust r3: servicio al límite de CPU; .NET r1: servicio al límite de CPU; .NET r2: servicio al límite de CPU; .NET r3: servicio al límite de CPU; Java r1: servicio al límite de CPU; Java r2: servicio al límite de CPU; Java r3: servicio al límite de CPU.

## Por lenguaje (todas sus corridas válidas)

| Lenguaje | n | Arranque s | CPU reposo % | Mem. reposo MiB | Imagen MiB |
|---|---:|---:|---:|---:|---:|
| Go | 12 | 0.40 [0.36–0.52] | 0.00 [0.00–0.00] | 4.2 [3.5–4.5] | 15.9 [15.9–15.9] |
| Rust | 12 | 0.36 [0.31–0.44] | 0.00 [0.00–0.00] | 2.9 [2.1–3.9] | 33.6 [33.6–33.6] |
| .NET | 12 | 1.62 [1.58–1.72] | 0.07 [0.06–0.09] | 21.9 [21.4–25.9] | 106.7 [106.7–106.7] |
| Java | 12 | 4.08 [4.00–4.14] | 0.18 [0.17–1.8] | 112.5 [107.3–119.2] | 214.6 [214.6–214.6] |

## Venta flash, obtener: p95 por tramo de VUs (ms)

| Lenguaje | 1-100 | 101-200 | 201-300 | 301-400 | 401-500 |
|---|---:|---:|---:|---:|---:|
| Go | 14.5 | 35.6 | 51.6 | 66.5 | 83.7 |
| Rust | 10.5 | 24.0 | 41.5 | 66.8 | 91.4 |
| .NET | 13.7 | 34.4 | 53.9 | 63.8 | 81.2 |
| Java | 33.9 | 51.4 | 73.2 | 93.7 | 116.1 |

Mediana entre corridas del p95 de cada tramo (las solicitudes hechas mientras había esa cantidad de VUs).

## Venta flash, listar: p95 por tramo de VUs (ms)

| Lenguaje | 1-100 | 101-200 | 201-300 | 301-400 | 401-500 |
|---|---:|---:|---:|---:|---:|
| Go | 28.3 | 58.3 | 72.2 | 87.3 | 108.9 |
| Rust | 15.4 | 34.5 | 62.8 | 123.8 | 179.8 |
| .NET | 24.1 | 49.0 | 68.6 | 82.4 | 101.4 |
| Java | 49.2 | 70.5 | 93.8 | 128.8 | 165.4 |

Mediana entre corridas del p95 de cada tramo (las solicitudes hechas mientras había esa cantidad de VUs).

