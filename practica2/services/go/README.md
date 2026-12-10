# Servicio de eventos en Go

## Índice

1. [Introducción](#introducción)
2. [Desarrollo](#desarrollo)
   - [Comandos](#comandos)
   - [Variables de entorno](#variables-de-entorno)
   - [Versiones](#versiones)
   - [Decisiones técnicas](#decisiones-técnicas)
   - [Limitaciones](#limitaciones)
3. [Conclusiones](#conclusiones)

## Introducción

Es la implementación en Go del servicio de consulta de eventos definido en
[proto/evento.proto](../../proto/evento.proto) y en
[docs/contrato.md](../../docs/contrato.md). Al arrancar carga en memoria el archivo
JSON de eventos y atiende por gRPC dos métodos: `ObtenerEvento`, que busca por ID,
y `ListarEventos`, que devuelve los primeros 50. También expone el health check
estándar de gRPC.

## Desarrollo

### Comandos

Para trabajar sin Docker se necesita Go y `protoc`. Si el Go instalado es anterior
al que pide `go.mod`, descarga solo la versión necesaria (con `GOTOOLCHAIN=auto`,
que es el valor por defecto).

Desde `services/go/`, primero se genera el código gRPC. Instala los plugins en
`bin/` y deja el resultado en `gen/`:

```bash
./generar.sh
```

Compilar:

```bash
go build -o bin/servidor ./cmd/servidor
```

Probar y revisar el código (`gofmt` no imprime nada si todo está bien):

```bash
go test ./...
go vet ./...
gofmt -l cmd internal
```

Correr en local, en el puerto 50051 (se detiene con Ctrl+C):

```bash
EVENTOS_PATH=../../data/eventos.json go run ./cmd/servidor
```

Con el servidor corriendo, se puede consultar desde la raíz del repositorio con
`grpcurl`:

```bash
grpcurl -plaintext -import-path proto -proto health.proto localhost:50051 grpc.health.v1.Health/Check
grpcurl -plaintext -import-path proto -proto evento.proto -d '{"id":"EVT-0001"}' localhost:50051 ticketera.v1.EventoService/ObtenerEvento
grpcurl -plaintext -import-path proto -proto evento.proto localhost:50051 ticketera.v1.EventoService/ListarEventos
```

Construir y correr la imagen, también desde la raíz porque el build necesita
`proto/` y `data/`:

```bash
docker build -f services/go/Dockerfile -t ticketera/eventos-go:1.0.0 .
docker run --rm --cpus 1 --memory 512m -p 50051:50051 ticketera/eventos-go:1.0.0
```

Las pruebas de equivalencia contra el contrato se explican en
[tests/equivalencia](../../tests/equivalencia/README.md):

```bash
tests/equivalencia/probar.sh go
```

### Variables de entorno

| Variable | Valor por defecto | Para qué sirve |
|---|---|---|
| `GRPC_PORT` | `50051` | Puerto gRPC. Debe ser un número entre 1 y 65535, si no el servicio termina con código 1 |
| `EVENTOS_PATH` | `/data/eventos.json` | Ruta del archivo de eventos |

A las dos se les quitan los espacios de los extremos, y si quedan vacías se usa el
valor por defecto.

### Versiones

| Componente | Versión | Dónde está |
|---|---|---|
| Go mínimo del módulo | 1.25.0 | `go.mod` |
| Go que compila la imagen | 1.26.11 (`golang:1.26.11-trixie`) | `Dockerfile` |
| `google.golang.org/grpc` | 1.80.0 | `go.mod` |
| `google.golang.org/protobuf` | 1.36.11 | `go.mod` |
| `protoc-gen-go` | 1.36.11 | `generar.sh` |
| `protoc-gen-go-grpc` | 1.6.2 | `generar.sh` |
| `protoc` en la imagen | el de Debian trixie, sin versión fija | `Dockerfile` |
| Imagen final | `distroless/static-debian13:nonroot`, fijada por digest | `Dockerfile` |

### Decisiones técnicas

**Estructura.** Separé el código en paquetes para poder probar cada parte por su
lado, y `main` solo los une:

| Carpeta | Qué hace |
|---|---|
| `cmd/servidor` | Arranca el servicio |
| `internal/config` | Lee las variables de entorno |
| `internal/eventos` | Carga, valida y guarda los eventos |
| `internal/servicio` | Implementa los métodos gRPC |
| `internal/servidor` | Salud y apagado del servidor |

**Código generado.** No lo guardo en el repositorio, se genera a partir del
`.proto` compartido. Así no puede quedar desactualizado. El paquete de Go se indica
con la opción `M` de `protoc`, para no tener que modificar el contrato.

**Validación del JSON.** Lo leo como una lista de mapas y reviso cada campo. Si lo
leyera directo a un `struct`, un campo que falta quedaría como texto vacío y una
clave `ID` se aceptaría como `id`. También reviso antes que el archivo sea UTF-8
válido, porque `encoding/json` reemplaza los bytes malos sin avisar.

**Fechas.** Además de interpretarlas con `time.Parse`, las vuelvo a escribir y
comparo con el texto original. `Parse` por sí solo acepta cosas como una hora de un
dígito o decimales en los segundos, y el contrato pide el formato exacto.

**Datos en memoria.** Uso un arreglo, que conserva el orden para el listado, y un
mapa por ID para no recorrer los 1000 eventos en cada búsqueda.

**Respuestas.** Cada solicitud crea un mensaje protobuf nuevo. No guardo respuestas
armadas ni escribo un log por solicitud, para que las cuatro implementaciones hagan
el mismo trabajo cuando se midan.

**Salud y apagado.** La salud empieza en `NOT_SERVING` y pasa a `SERVING` cuando
los datos ya están cargados y el puerto abierto. Al recibir SIGINT o SIGTERM vuelve
a `NOT_SERVING` y espera hasta 5 segundos las solicitudes en curso antes de cortar.

**Logs.** Son líneas JSON con `log/slog`, de la librería estándar.

**Imagen.** Se compila en una etapa aparte, con `CGO_ENABLED=0` para tener un
binario estático y sin símbolos para que pese menos. Gracias a eso la imagen final
puede ser la `static` de distroless, que no trae shell ni gestor de paquetes. Corre
con el usuario 65532, sin privilegios. El JSON va copiado dentro para que la imagen
funcione sola, y Compose monta el suyo encima.

### Limitaciones

- No usa TLS. La comunicación va en texto plano, pensada para una red local.
- Los datos se cargan una sola vez al arrancar. Para ver cambios en el archivo hay
  que reiniciar el servicio.
- No acepta exactamente los mismos archivos que Rust. Un escape `\ud800` suelto o un
  campo extra con 200 arreglos anidados Go los carga (el `\ud800` queda como el
  carácter de reemplazo `U+FFFD`) y Rust los rechaza. El dataset del proyecto no
  tiene ninguno de estos casos.
- `Health/Watch` de un nombre desconocido envía `SERVICE_UNKNOWN` y deja la conexión
  abierta. En Rust responde `NOT_FOUND`.
- `Health/Check` de un nombre desconocido responde `NOT_FOUND` en los dos, pero con
  distinto mensaje: `unknown service` en Go y `service not registered` en Rust.
- Si hay un cliente con un `Watch` abierto, el apagado tarda unos 5 segundos, que es
  el plazo máximo.
- Con 1 CPU de límite, Go usa `GOMAXPROCS` 2, mientras que Tokio en Rust usa 1 solo
  hilo de trabajo. Hay que tenerlo presente al comparar mediciones.

## Conclusiones

- El servicio cumple los casos del contrato y responde igual que las otras
  implementaciones. En esos casos solo cambia el texto de los mensajes de error.
- La librería de gRPC ya trae el health check y el cierre ordenado, así que casi todo
  el código propio es la carga y la validación de los datos.
- En la validación hubo que ser explícito, porque `encoding/json` y `time.Parse` son
  más permisivos que el contrato.
- Con el binario estático la imagen final queda pequeña y sin herramientas extra.
