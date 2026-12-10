# SA_PRACTICA2_GRUPO23

Practica 2 de Software Avanzado (USAC): benchmarking de un servicio gRPC de consulta de eventos en Go, Rust, .NET y Spring Boot.

## Estructura

```
proto/            evento.proto (contrato unico), health.proto (solo para la sonda)
data/             eventos.json (1000 eventos), generador determinista y SHA-256
services/         go/ rust/ dotnet/ java/
benchmarks/       ghz/ (escenario constante, imagen de carga, sonda de salud), k6/, metrics/
scripts/          benchmark.sh (orquestador), summarize.py, lib/
results/          raw/ processed/ charts/   (pilot/ no versionado)
docs/             contrato.md, metodologia.md, resultados.md, adr/
docker-compose.yml  Makefile
```

## Inicio rapido

```
make check
make build LANGS=dotnet
make pilot LANGS=dotnet      # humo, resultados en results/pilot (no oficiales)
make benchmark               # bateria oficial (requiere los 4 servicios y k6)
```

Contrato y reglas de equivalencia: [docs/contrato.md](docs/contrato.md). Metodologia, parametros, limites y como interpretar errores: [docs/metodologia.md](docs/metodologia.md). Dudas abiertas (Aspire AppHost, RPC a medir, rampa): [docs/adr/](docs/adr/).

## Estado

- Servicio .NET con pruebas, imagen y piloto ghz: implementado (ver metodologia, seccion 9).
- Go, Rust, Java, k6 y recolector: a cargo de Jorge Manuel Atz Muñoz y Juan José Rodas Mansilla.
- Corrida oficial (48 corridas) y [reporte](docs/resultados.md): listos. Lenguaje recomendado para Inventario: Go ([ADR 0004](docs/adr/0004-lenguaje-inventario.md)).
