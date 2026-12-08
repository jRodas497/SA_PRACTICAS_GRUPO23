# Practica 2 - Ticketera. Ver README.md y docs/metodologia.md.
SHELL := /bin/bash
LANGS ?= go rust dotnet java
BENCH := scripts/benchmark.sh

.PHONY: help check build benchmark pilot summarize test-dotnet dataset payloads down

help:
	@echo "make check          verifica dependencias, hardware y hash del dataset"
	@echo "make build          construye imagenes (servicios + generador de carga)"
	@echo "make pilot          bateria reducida (5s/10s, 1 rep) -> results/pilot (NO oficial)"
	@echo "make benchmark      bateria OFICIAL (30s/60s, 3 reps) -> results/raw   [LANGS='dotnet' para uno]"
	@echo "make summarize      procesa results/raw -> results/processed"
	@echo "make test-dotnet    pruebas xUnit del servicio .NET (en contenedor)"
	@echo "make dataset        regenera data/eventos.json y los payloads (determinista)"
	@echo "make down           detiene recursos del proyecto compose 'ticketera'"

check:
	$(BENCH) check

build:
	$(BENCH) --langs "$(LANGS)" build

pilot:
	$(BENCH) --mode pilot --langs "$(LANGS)" --skip-build run
	python3 scripts/summarize.py --root results/pilot/raw --out results/pilot/processed

benchmark: build
	$(BENCH) --mode official --langs "$(LANGS)" --skip-build run
	python3 scripts/summarize.py

summarize:
	python3 scripts/summarize.py

test-dotnet:
	docker build -f services/dotnet/Dockerfile --target test -t ticketera/eventos-dotnet-test:local .

dataset:
	python3 data/generar_eventos.py
	python3 benchmarks/ghz/gen_payloads.py

down:
	docker rm -f ticketera-loadgen 2>/dev/null || true
	docker compose --profile go --profile rust --profile dotnet --profile java down --remove-orphans
