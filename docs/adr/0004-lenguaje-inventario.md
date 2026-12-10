# ADR 0004: lenguaje para el servicio de Inventario

Estado: **borrador para revisión del equipo.** Los criterios y los pesos se proponen antes de la corrida oficial. La decisión queda pendiente de los datos oficiales (`results/raw`) y del acuerdo de los tres integrantes.

## Contexto

- **Qué hace Inventario.** Es un supuesto: el enunciado no lo define. Lleva la disponibilidad de asientos por evento, los reserva y los libera, y debe evitar la sobreventa durante una venta flash, con transacciones contra la base de datos.
- **Qué mide el benchmark de esta práctica.** Lecturas gRPC en memoria con 1 vCPU y 512 MiB ([resultados.md](../resultados.md)). Sirve como evidencia del costo de cada runtime (latencia de cola, CPU por solicitud, memoria, arranque e imagen). **No** prueba escrituras, transacciones, consistencia ni concurrencia de reservas.
- **Transparencia.** El equipo ya vio el piloto, que no es oficial. Los pesos de abajo salen de lo que necesita Inventario, no de esos datos.

## Opciones

Go, Rust, .NET 8 y Java 21 con Spring Boot 4, en las versiones de [resultados.md §2.3](../resultados.md#23-versiones).

## Criterios

**Condiciones que descartan una opción**, salvo que la causa se identifique y no dependa del lenguaje:

- errores del servicio en alguna corrida oficial válida, sin contar los cortes de fin de ventana de ghz;
- reinicio por falta de memoria (OOM) o salud que deja de responder `SERVING` durante la carga.

**Criterios con peso:**

| | Criterio | Tipo | Cómo se mide | Peso |
|---|---|---|---|---:|
| C1 | Latencia de cola en venta flash | Medido | p99 de la venta flash, obtener y listar | 25 |
| C2 | Throughput por vCPU | Medido | RPS exitoso en carga constante, obtener y listar | 15 |
| C3 | Memoria | Medido | Memoria máxima bajo carga, y en reposo | 10 |
| C4 | Arranque | Medido | Segundos hasta `SERVING` | 10 |
| C5 | Imagen | Medido | MiB sin comprimir | 5 |
| C6 | Mantenibilidad | Juicio del equipo | Experiencia del equipo; bibliotecas maduras para PostgreSQL, transacciones y pruebas | 25 |
| C7 | Operabilidad | Juicio del equipo | Métricas, trazas, perfiles y diagnóstico en producción | 10 |

Lo medido pesa 65 y el juicio del equipo 35. Por qué:

- **C1 pesa más que C2.** En la venta flash, lo que siente el usuario es la cola de la latencia, no el promedio.
- **C6 pesa igual que C1.** Lo más riesgoso de Inventario es escribir bien la lógica transaccional, y eso este benchmark no lo mide.
- **C4 pesa poco.** Las ventas se anuncian con anticipación, así que se puede escalar antes del pico.

## Método de puntaje

1. **Criterios medidos.** Se usa la mediana de las 3 corridas de cada grupo. El mejor valor recibe 1 y los demás, su proporción:
   - si menor es mejor: puntaje = mejor / valor;
   - si mayor es mejor: puntaje = valor / mejor.

   Si un criterio abarca varios grupos (obtener y listar), se promedian sus puntajes.
2. **Grupos con el generador saturado.** No cuentan para C1 ni C2, y el reporte lo declara.
3. **Criterios de juicio.** Cada uno recibe de 1 a 5, por consenso de los tres integrantes y con una línea de justificación. Se divide entre 5.
4. **Total.** Σ peso × puntaje, sobre 100.
5. **Sensibilidad.** Se repite el cálculo moviendo 10 puntos de lo medido al juicio, y luego al revés. Si el ganador cambia, el ADR lo dice y explica la elección.

## Decisión

**Pendiente: corrida oficial y acuerdo del equipo.** Aquí irán:

- la tabla de puntajes, con cada cifra citada desde `results/processed`;
- la opción elegida;
- los votos de los tres integrantes.

## Consecuencias

**Pendiente.** Sea cual sea la elección, antes de construir Inventario hay que hacer las pruebas que este benchmark no cubre ([resultados.md §6](../resultados.md#6-limitaciones-y-trabajo-futuro)):

- reservas concurrentes contra PostgreSQL sin sobreventa;
- corridas largas con los eventos de GC registrados;
- un generador en otra máquina.
