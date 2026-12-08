# Pruebas de equivalencia

`probar.sh` revisa que las implementaciones del servicio de eventos (Go, Rust,
Java y .NET) respondan igual según [docs/contrato.md](../../docs/contrato.md).
Construye cada imagen, la levanta en un contenedor, le hace las mismas llamadas
gRPC y compara los resultados.

## Qué se necesita

- Docker con BuildKit.
- `grpcurl` y `jq`.
- `bash` 4.4 o superior y las utilidades `timeout`, `diff` y `cmp`.
- Internet la primera vez, para descargar las imágenes base y las dependencias.

No hace falta tener instalados Go, Rust, Java ni .NET, porque todo se compila
dentro de Docker.

## Cómo correrlo

Desde la raíz del repositorio:

```bash
tests/equivalencia/probar.sh              # las cuatro implementaciones
tests/equivalencia/probar.sh go rust      # solo las indicadas
```

Nombres disponibles: `go`, `rust`, `java` y `dotnet`.

El script usa nombres propios para no chocar con lo que ya esté corriendo:

- Las imágenes se etiquetan `ticketera/eventos-<nombre>:equivalencia`.
- Cada contenedor recibe un puerto libre en `127.0.0.1`.
- `data/eventos.json` se monta en `/data/eventos.json`, igual que en Compose.
- Al terminar, aunque falle o se interrumpa, borra sus contenedores y archivos
  temporales. Las imágenes se conservan para que la siguiente corrida sea más rápida.

Los contenedores corren sin límites de CPU ni de memoria. Estas pruebas revisan
el comportamiento, no el rendimiento.

## Casos que cubre

La numeración es la misma de la tabla del contrato.

| # | Prueba | Resultado esperado |
|---|---|---|
| 1 | `ObtenerEvento` de `EVT-0001` | El evento completo, igual al del JSON |
| 2 | `ObtenerEvento` de `EVT-1000` | El evento completo, igual al del JSON |
| 3 | `ObtenerEvento` con id vacío | `INVALID_ARGUMENT` |
| 4 | `ObtenerEvento` de `NO-EXISTE` | `NOT_FOUND` |
| 5 | `ObtenerEvento` de `evt-0001` | `NOT_FOUND` |
| 6 | `ObtenerEvento` de `EVT-1001` | `NOT_FOUND` |
| 7 | `ListarEventos` | Los primeros 50 del JSON, en el mismo orden |
| 8 | Health `Check` de `""` y de `ticketera.v1.EventoService` | `SERVING` |
| 9 | Health `Check` de `otro` | `NOT_FOUND` |
| 10 | `EVENTOS_PATH` a un archivo que no existe, y un JSON inválido | El contenedor termina solo, con código distinto de 0 y un error en el log |

Los casos 8 y 10 tienen dos comprobaciones cada uno, así que son 12 por
implementación.

Los valores esperados se sacan de `data/eventos.json` con `jq`. Las llamadas usan
los archivos de `proto/`, por lo que los servicios no necesitan reflection. En los
errores se revisa el código de salida de `grpcurl`, que es 64 más el código gRPC
(`INVALID_ARGUMENT` = 67, `NOT_FOUND` = 69).

## Cómo leer el resultado

La salida tiene cuatro partes:

1. **Casos por implementación.** Cada uno aparece como `PASA` o `FALLA`. Un fallo
   muestra el comando usado y la diferencia con lo esperado, y no detiene a los
   demás casos. En el caso 10 se muestra además la línea de error del log.
2. **Comparación.** Con dos o más implementaciones, las respuestas y los códigos
   de los casos 1 a 9 se comparan contra la primera. `IGUAL` significa que
   coinciden todos. `DIFIERE` va seguido de un `diff`, donde las líneas con `-`
   son de la primera y las líneas con `+` son de la otra.
3. **Mensajes de error.** Se listan juntos por caso solo como información. El
   contrato fija el código, no el texto, así que pueden ser distintos.
4. **Resumen.** Casos aprobados por implementación y la lista de fallos.

Si una implementación no llega a responder `SERVING` (espera hasta 90 s), se
muestran sus logs, se omiten sus demás casos y no entra en la comparación.

En el caso 10 no se comparan los códigos de salida entre implementaciones, porque
el contrato solo pide que sean distintos de 0.

| Código de salida | Significado |
|---|---|
| 0 | Todo correcto |
| 1 | Falló algún caso o hay diferencias |
| 2 | Nombre de implementación desconocido o falta una herramienta |
| 129, 130, 143 | Se interrumpió la ejecución |

## Cómo agregar otra implementación

Se agrega una línea a la lista `IMPLEMENTACIONES` de `probar.sh` con el nombre, el
Dockerfile y el contexto de construcción. La ruta del Dockerfile es relativa al
contexto, como en `docker-compose.yml`:

```bash
  "nombre  services/nombre/Dockerfile  ."
```

El nombre va en minúsculas y sin espacios, porque forma parte del tag de la imagen
y del nombre de los contenedores. El servicio debe cumplir el contrato: escuchar en
el puerto `50051`, leer `EVENTOS_PATH` (por defecto `/data/eventos.json`) y terminar
con error si los datos no son válidos.
