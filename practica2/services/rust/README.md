# Servicio de eventos en Rust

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

Es la implementación en Rust del servicio de consulta de eventos definido en
[proto/evento.proto](../../proto/evento.proto) y en
[docs/contrato.md](../../docs/contrato.md). Al arrancar carga en memoria el archivo
JSON de eventos y atiende por gRPC dos métodos: `ObtenerEvento`, que busca por ID,
y `ListarEventos`, que devuelve los primeros 50. También expone el health check
estándar de gRPC. Usa `tonic` para gRPC y `tokio` como runtime asíncrono.

## Desarrollo

### Comandos

Para trabajar sin Docker se necesita `rustup` y `protoc`. La versión del compilador
está en `rust-toolchain.toml`, así que `rustup` usa esa dentro de la carpeta.

El código gRPC no se genera con un comando aparte: lo hace `build.rs` al compilar y
queda dentro de `target/`.

Desde `services/rust/`, compilar (esto incluye generar el código):

```bash
cargo build --release --locked
```

Probar y revisar el código (los dos últimos necesitan los componentes `clippy` y
`rustfmt`):

```bash
cargo test --locked
cargo clippy --all-targets --locked -- -D warnings
cargo fmt --check
```

Correr en local, en el puerto 50051 (se detiene con Ctrl+C):

```bash
EVENTOS_PATH=../../data/eventos.json cargo run --release --locked
```

Con el servidor corriendo, se puede consultar desde la raíz del repositorio con
`grpcurl`:

```bash
grpcurl -plaintext -import-path proto -proto health.proto localhost:50051 grpc.health.v1.Health/Check
grpcurl -plaintext -import-path proto -proto evento.proto -d '{"id":"EVT-0001"}' localhost:50051 ticketera.v1.EventoService/ObtenerEvento
grpcurl -plaintext -import-path proto -proto evento.proto localhost:50051 ticketera.v1.EventoService/ListarEventos
```

Construir y correr la imagen, también desde la raíz porque el build necesita
`proto/` y `data/`. El Dockerfile requiere BuildKit:

```bash
docker build -f services/rust/Dockerfile -t ticketera/eventos-rust:1.0.0 .
docker run --rm --cpus 1 --memory 512m -p 50051:50051 ticketera/eventos-rust:1.0.0
```

Las pruebas de equivalencia contra el contrato se explican en
[tests/equivalencia](../../tests/equivalencia/README.md):

```bash
tests/equivalencia/probar.sh rust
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
| Compilador de Rust | 1.96.0 | `rust-toolchain.toml` |
| Edición | 2024 | `Cargo.toml` |
| `tonic`, `tonic-health`, `tonic-prost`, `tonic-prost-build` | 0.14.9 | `Cargo.toml` |
| `prost` | 0.14.6 | `Cargo.toml` |
| `tokio` | 1.54.1 | `Cargo.toml` |
| `serde_json` | 1.0.157 | `Cargo.toml` |
| Imagen de compilación | `rust:1.96.0-trixie` | `Dockerfile` |
| `protoc` en la imagen | el de Debian trixie, sin versión fija | `Dockerfile` |
| Imagen final | `distroless/cc-debian13:nonroot`, fijada por digest | `Dockerfile` |

### Decisiones técnicas

**Estructura.** Separé una librería (`lib.rs`) del ejecutable (`main.rs`), para que
las pruebas de `tests/` puedan levantar el servidor igual que `main`:

| Archivo | Qué hace |
|---|---|
| `src/main.rs` | Arranca el servicio y maneja las señales |
| `src/config.rs` | Lee las variables de entorno |
| `src/eventos.rs` | Carga, valida y guarda los eventos |
| `src/servicio.rs` | Implementa los métodos gRPC |
| `src/servidor.rs` | Salud y apagado del servidor |
| `src/proto.rs` | Incluye el código generado |

**Versiones exactas.** Las dependencias van con `=` en `Cargo.toml` y se compila con
`--locked`, para que todos obtengan el mismo resultado.

**Validación del JSON.** Leo una lista de objetos con `serde_json` y reviso cada
campo a mano. Así controlo qué falta o no es texto y doy un mensaje que dice en qué
evento está el error.

**Fechas.** Las valido yo mismo (formato exacto, días de cada mes y años bisiestos).
Solo se necesitaba eso, y no quise agregar una librería de fechas.

**Datos en memoria.** Uso un `Vec`, que conserva el orden para el listado, y un
`HashMap` por ID para no recorrer los 1000 eventos en cada búsqueda.

**Respuestas.** Cada solicitud crea un mensaje protobuf nuevo. No guardo respuestas
armadas ni escribo un log por solicitud, para que las cuatro implementaciones hagan
el mismo trabajo cuando se midan.

**TCP_NODELAY.** Lo activo a mano. Como le paso a `tonic` un puerto que ya abrí, no
se aplican las opciones TCP de su constructor, y sin esto las respuestas pequeñas se
podrían retrasar.

**Salud y apagado.** La salud empieza en `NOT_SERVING` y pasa a `SERVING` cuando
los datos ya están cargados y el puerto abierto. Al recibir SIGINT o SIGTERM vuelve
a `NOT_SERVING` y espera hasta 5 segundos las solicitudes en curso antes de cortar.

**Logs.** Son líneas JSON que armo con `serde_json`. Solo se registra el arranque,
el apagado y los errores, así que no agregué una librería de logs.

**Imagen.** Se compila en una etapa aparte, con caché para no descargar y compilar
todo cada vez. Antes de compilar se actualizan las fechas de los archivos, para que
la caché no reutilice una compilación vieja. El binario necesita las librerías de C
del sistema, por eso la imagen final es la `cc` de distroless, que no trae shell ni
gestor de paquetes. Corre con el usuario 65532, sin privilegios. El JSON va copiado
dentro para que la imagen funcione sola, y Compose monta el suyo encima.

### Limitaciones

- No usa TLS. La comunicación va en texto plano, pensada para una red local.
- Los datos se cargan una sola vez al arrancar. Para ver cambios en el archivo hay
  que reiniciar el servicio.
- No acepta exactamente los mismos archivos que Go. Un escape `\ud800` suelto o un
  campo extra con 200 arreglos anidados Rust los rechaza (`serde_json` tiene un
  límite de anidación) y Go los carga. El dataset del proyecto no tiene ninguno de
  estos casos.
- `Health/Watch` de un nombre desconocido responde `NOT_FOUND`. En Go envía
  `SERVICE_UNKNOWN` y deja la conexión abierta.
- `Health/Check` de un nombre desconocido responde `NOT_FOUND` en los dos, pero con
  distinto mensaje: `service not registered` en Rust y `unknown service` en Go.
- Si hay un cliente con un `Watch` abierto, el apagado tarda unos 5 segundos, que es
  el plazo máximo.
- Con 1 CPU de límite, Tokio usa 1 solo hilo de trabajo, mientras que Go usa
  `GOMAXPROCS` 2. Hay que tenerlo presente al comparar mediciones.
- Corriendo en local escucha solo en IPv4 (`0.0.0.0`), mientras que Go escucha en
  IPv4 e IPv6.

## Conclusiones

- El servicio cumple los casos del contrato y responde igual que las otras
  implementaciones. En esos casos solo cambia el texto de los mensajes de error.
- Generar el código desde `build.rs` simplifica el trabajo: compilar basta y no hay
  archivos generados que mantener.
- El tipado de Rust obliga a manejar cada error, y eso ayudó a que los fallos al
  cargar los datos terminen con un mensaje claro.
- Pasarle a `tonic` un puerto propio da más control, pero hay que acordarse de
  configurar lo que su constructor hacía solo.
