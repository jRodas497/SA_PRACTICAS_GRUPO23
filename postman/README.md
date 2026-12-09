# Colección de Postman y flujo de prueba

Guía para levantar cualquiera de las cuatro implementaciones del servicio de eventos
(Go, Rust, .NET, Java) y ejecutar todos sus endpoints, a mano con Postman o de forma
automática con `grpcurl`. Las cuatro cumplen el mismo contrato ([docs/contrato.md](../docs/contrato.md)),
así que la colección y las salidas son las mismas para todas.

| Archivo | Para qué |
|---|---|
| `README.md` | Esta guía: levantar un servicio, procesos automatizados y armar la colección |
| `flujo.md` | Flujo de la colección, salidas esperadas de cada petición y problemas comunes |
| `ticketera-p2.postman_environment.json` | Entorno de Postman con la variable `servidor` (`localhost:50051`) |
| `flujo.sh` | Las mismas 10 peticiones de la colección, en el mismo orden, con `grpcurl` |

El servicio habla gRPC sobre HTTP/2 sin TLS en el puerto `50051` y **no tiene reflection**:
Postman y `grpcurl` necesitan los `.proto` de [proto/](../proto). Postman no ofrece exportar a
archivo las colecciones con peticiones gRPC, por eso la colección se arma una vez siguiendo la
sección 2 (unos 10 minutos) y `flujo.sh` es su versión ejecutable.

## Endpoints

| Método | Mensaje | Respuesta |
|---|---|---|
| `ticketera.v1.EventoService/ObtenerEvento` | `{"id":"EVT-0001"}` | El `Evento` (id, nombre, descripcion, fecha, ubicacion). Id vacío: `INVALID_ARGUMENT`. Id que no existe: `NOT_FOUND` |
| `ticketera.v1.EventoService/ListarEventos` | `{}` | `{"eventos":[...]}` con los primeros 50 del dataset, `EVT-0001` a `EVT-0050` |
| `grpc.health.v1.Health/Check` | `{"service":""}` o `{"service":"ticketera.v1.EventoService"}` | `{"status":"SERVING"}`. Otro nombre: `NOT_FOUND` |

## Requisitos

- Docker con Compose v2. No hace falta instalar Go, Rust, .NET ni Java: todo compila dentro de Docker.
- Postman **de escritorio** (v11 o v12). La versión web solo envía gRPC a `localhost` con el Postman Desktop Agent.
- Para `flujo.sh`: `grpcurl` y `jq`. `grpcurl` se instala con `go install github.com/fullstorydev/grpcurl/cmd/grpcurl@v1.9.3`
  o con el binario de sus releases en GitHub; `jq` viene en el gestor de paquetes del sistema.

## 1. Levantar un servicio

> **Antes de cualquier `docker compose` o `make`:** `export COMPOSE_PROJECT_NAME=ticketera-p2`.
> `docker-compose.yml` usa el nombre de proyecto `ticketera`. Si en la misma máquina corre otro
> proyecto de Compose con ese nombre (por ejemplo, el de la Práctica 1), un `down --remove-orphans`
> borra sus contenedores, y `scripts/benchmark.sh` hace ese `down` al terminar **cualquier** acción
> (`make check`, `make build`, `make pilot`, `make benchmark`, `make down`). La variable tiene
> prioridad sobre el `name:` del archivo; con ella el `down` solo toca los recursos de esta práctica
> (comprobado con `docker compose --dry-run ... down --remove-orphans`).

### 1.1 A mano con Docker Compose

Los cuatro servicios publican el puerto `50051`, así que se levanta **uno a la vez**:

```bash
export COMPOSE_PROJECT_NAME=ticketera-p2
docker compose --profile java build java        # o go, rust, dotnet (la primera vez tarda unos minutos)
docker compose --profile java up -d java
docker compose --profile java ps                # STATUS: Up
docker logs ticketera-java                      # Go, Rust y Java informan que cargaron 1000 eventos; .NET no escribe nada si arranca bien
```

Cambiar de implementación:

```bash
docker compose --profile java down
docker compose --profile go up -d go
```

Cada contenedor corre con 1 vCPU y 512 MB, monta `data/eventos.json` en solo lectura y responde en
`localhost:50051`. Java tarda unos segundos en responder `SERVING`; los otros, menos de uno.

### 1.2 A mano sin Compose

```bash
docker build -f services/go/Dockerfile -t ticketera/eventos-go:1.0.0 .
docker run -d --name ticketera-go --cpus 1 --memory 512m --memory-swap 512m -p 50051:50051 \
  -v "$PWD/data/eventos.json:/data/eventos.json:ro" ticketera/eventos-go:1.0.0
docker rm -f ticketera-go                       # al terminar
```

Si el puerto `50051` está ocupado, publica otro (`-p 50052:50051`) y cambia la variable `servidor`
del entorno de Postman, o pásalo a `flujo.sh` (`postman/flujo.sh localhost:50052`).

### 1.3 Procesos automatizados

| Comando | Qué hace |
|---|---|
| `postman/flujo.sh [host:puerto]` | Ejecuta las 10 peticiones de la colección contra el servicio levantado y compara las respuestas con `data/eventos.json`. Espera hasta 30 s a que responda `SERVING` |
| `tests/equivalencia/probar.sh [go rust java dotnet]` | Construye cada imagen, la levanta en un puerto libre, ejecuta 12 casos del contrato (incluido el dataset inválido) y compara las cuatro entre sí. Ver [tests/equivalencia](../tests/equivalencia/README.md) |
| `make build` | Construye las cuatro imágenes y el generador de carga |
| `make pilot` | Batería corta de carga (no oficial) en `results/pilot/` |
| `make benchmark` | Batería oficial: un servicio a la vez, calentamiento, 3 repeticiones, resultados en `results/raw/` y `results/processed/`. Ver [docs/metodologia.md](../docs/metodologia.md) |

Los `make` se ejecutan con `COMPOSE_PROJECT_NAME=ticketera-p2` exportado (aviso del inicio de la sección).

## 2. Armar la colección en Postman

Se hace una vez por persona; después solo se cambia el servicio que está levantado.

1. **Entorno.** *Import* → `postman/ticketera-p2.postman_environment.json`. Selecciona
   **Ticketera P2 local** en el selector de entornos (arriba a la derecha).
2. **Petición gRPC.** *New* → **gRPC**. En la URL escribe `{{servidor}}`. El candado (*Enable TLS*)
   debe quedar **apagado**: el servicio no usa TLS.
3. **Definición del servicio.** Pestaña *Service definition* → *Import a .proto file* →
   `proto/evento.proto` → *Next* → nombre `ticketera-evento`, versión `1.0.0` → *Import as API*.
   Repite con `proto/health.proto` y el nombre `grpc-health`. Las dos quedan guardadas en el
   workspace y cada petición elige la suya.
4. **Método y mensaje.** En *Select a method* elige el método de la tabla, pega el mensaje y presiona
   **Invoke**. La línea de estado muestra el código gRPC: `0 OK`, `3 INVALID_ARGUMENT` o `5 NOT_FOUND`.
5. **Prueba.** En *Scripts* → *After response* pega el script de la petición (abajo). El resultado
   aparece en la pestaña *Test results* de la respuesta.
6. **Guardar.** *Save As* → colección nueva **Ticketera P2 - EventoService** (o la existente) con el
   nombre de la tabla. Para las siguientes, duplica una petición guardada y cambia método, mensaje y script.

| # | Nombre | Definición | Método | Mensaje | Estado esperado | Caso del contrato |
|---|---|---|---|---|---|---|
| 01 | Salud global | grpc-health | `Health/Check` | `{"service": ""}` | `0 OK`, `SERVING` | 8 |
| 02 | Salud de EventoService | grpc-health | `Health/Check` | `{"service": "ticketera.v1.EventoService"}` | `0 OK`, `SERVING` | 8 |
| 03 | Salud de servicio desconocido | grpc-health | `Health/Check` | `{"service": "otro"}` | `5 NOT_FOUND` | 9 |
| 04 | Listar eventos | ticketera-evento | `EventoService/ListarEventos` | `{}` | `0 OK`, 50 eventos | 7 |
| 05 | Obtener EVT-0001 | ticketera-evento | `EventoService/ObtenerEvento` | `{"id": "EVT-0001"}` | `0 OK` | 1 |
| 06 | Obtener EVT-1000 (último) | ticketera-evento | `EventoService/ObtenerEvento` | `{"id": "EVT-1000"}` | `0 OK` | 2 |
| 07 | Obtener con id vacío | ticketera-evento | `EventoService/ObtenerEvento` | `{"id": ""}` | `3 INVALID_ARGUMENT` | 3 |
| 08 | Obtener NO-EXISTE | ticketera-evento | `EventoService/ObtenerEvento` | `{"id": "NO-EXISTE"}` | `5 NOT_FOUND` | 4 |
| 09 | Obtener evt-0001 (minúsculas) | ticketera-evento | `EventoService/ObtenerEvento` | `{"id": "evt-0001"}` | `5 NOT_FOUND` | 5 |
| 10 | Obtener EVT-1001 (fuera de rango) | ticketera-evento | `EventoService/ObtenerEvento` | `{"id": "EVT-1001"}` | `5 NOT_FOUND` | 6 |

Scripts de *After response* (API `pm.response` de Postman para gRPC):

```js
// 01 y 02: salud
pm.test('0 OK', () => pm.response.to.have.statusCode(0));
pm.test('SERVING', () => pm.expect(['SERVING', 1]).to.include(pm.response.messages.idx(0).data.status));

// 04: listado
pm.test('0 OK', () => pm.response.to.have.statusCode(0));
pm.test('50 eventos en orden', () => {
  const eventos = pm.response.messages.idx(0).data.eventos;
  pm.expect(eventos).to.have.lengthOf(50);
  pm.expect(eventos[0].id).to.eql('EVT-0001');
  pm.expect(eventos[49].id).to.eql('EVT-0050');
});

// 05 y 06: consulta (cambia el id)
pm.test('0 OK', () => pm.response.to.have.statusCode(0));
pm.test('devuelve EVT-0001', () => pm.expect(pm.response.messages.idx(0).data.id).to.eql('EVT-0001'));

// 07: id vacío (3 = INVALID_ARGUMENT)
pm.test('3 INVALID_ARGUMENT', () => pm.response.to.have.statusCode(3));

// 03, 08, 09 y 10: no existe (5 = NOT_FOUND)
pm.test('5 NOT_FOUND', () => pm.response.to.have.statusCode(5));
```

Si tu versión de Postman ejecuta colecciones con peticiones gRPC (*Run collection*), corre las 10 en
orden con sus tests; si no, invócalas una por una en el orden de la tabla. Para compartir la colección,
invita al equipo a un workspace de Postman: Postman no ofrece exportar a JSON las colecciones con
peticiones gRPC. Fuera de Postman, `flujo.sh` ejecuta lo mismo.

Qué devuelve cada petición y qué revisar si algo falla: [flujo.md](flujo.md).
