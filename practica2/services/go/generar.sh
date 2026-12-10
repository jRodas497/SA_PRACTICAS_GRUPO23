#!/usr/bin/env bash
# generar.sh crea el código de Go a partir de proto/evento.proto
set -euo pipefail

# Ubicación en la carpeta del script
cd "$(dirname "${BASH_SOURCE[0]}")"

# Instalación local de los plugins con versión fija
GOBIN="${PWD}/bin" go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.11
GOBIN="${PWD}/bin" go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.6.2

# Destino de los paquetes de Go sin modificar el contrato
modulo="ticketera/eventos"
mapeo="Mevento.proto=${modulo}/gen/ticketerav1;ticketerav1"

# Generación de los mensajes y del servicio gRPC
protoc \
  --plugin=protoc-gen-go="${PWD}/bin/protoc-gen-go" \
  --plugin=protoc-gen-go-grpc="${PWD}/bin/protoc-gen-go-grpc" \
  --proto_path=../../proto \
  --go_out=. \
  --go_opt="module=${modulo}" \
  --go_opt="${mapeo}" \
  --go-grpc_out=. \
  --go-grpc_opt="module=${modulo}" \
  --go-grpc_opt="${mapeo}" \
  evento.proto
