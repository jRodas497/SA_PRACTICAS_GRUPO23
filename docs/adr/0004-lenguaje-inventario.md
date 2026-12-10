# ADR 0004: lenguaje para el servicio de Inventario

Estado: **aceptado.** El equipo elige **Go**. Los criterios y los pesos se propusieron antes de la corrida oficial; los votos se dieron después, con los resultados ya disponibles.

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

**Se elige Go**, con 92.3 puntos de 100.

Criterios medidos, con la corrida oficial del 10/12/2026 ([agregado.csv](../../results/processed/agregado.csv)). Ningún grupo tuvo el generador saturado. Ninguna opción cae en las condiciones de descarte: los únicos errores son de cierre del generador ([resultados.md §2.6](../resultados.md#26-métricas-y-agregación)) y ninguna corrida falló.

| Criterio (peso) | Go | Rust | .NET | Java |
|---|---:|---:|---:|---:|
| C1 (25) | 23.6 | 18.7 | 25.0 | 16.4 |
| C2 (15) | 14.0 | 15.0 | 14.8 | 8.9 |
| C3 (10) | 5.8 | 10.0 | 1.9 | 0.6 |
| C4 (10) | 9.0 | 10.0 | 2.2 | 0.9 |
| C5 (5) | 5.0 | 2.4 | 0.7 | 0.4 |
| **Medido (65)** | **57.3** | **56.0** | **44.6** | **27.2** |

C3 abarca memoria bajo carga y en reposo; el método no decía cómo combinarlas y aquí pesan la mitad cada una (la carga es el promedio de los cuatro grupos). Promediando los cinco valores por igual, Go queda en 56.7 y Rust en 56.0: el orden no cambia.

Votos de 1 a 5. Cada integrante dio una sola nota por lenguaje, que se aplica a C6 (mantenibilidad) y a C7 (operabilidad). El método preveía una nota por consenso; como hubo diferencias, se usa el promedio.

| Integrante | Go | Rust | .NET | Java |
|---|---:|---:|---:|---:|
| Juan José Rodas Mansilla | 5 | 5 | 3 | 2 |
| Jorge Manuel Atz Muñoz | 5 | 4 | 3 | 1 |
| Isaac Mahanaim Loarca Bautista | 5 | 5 | 4 | 2 |
| **Promedio** | **5.00** | **4.67** | **3.33** | **1.67** |

Resultado:

| Criterio (peso) | Go | Rust | .NET | Java |
|---|---:|---:|---:|---:|
| Medido (65) | 57.3 | 56.0 | 44.6 | 27.2 |
| C6 Mantenibilidad (25) | 25.0 | 23.3 | 16.7 | 8.3 |
| C7 Operabilidad (10) | 10.0 | 9.3 | 6.7 | 3.3 |
| **Total (100)** | **92.3** | **88.7** | **67.9** | **38.9** |

**Sensibilidad.** El orden no cambia en ningún caso:

| Reparto medido / juicio | Go | Rust | .NET | Java |
|---|---:|---:|---:|---:|
| 75 / 25 | 91.1 | 87.9 | 68.1 | 39.7 |
| 65 / 35 (el usado) | 92.3 | 88.7 | 67.9 | 38.9 |
| 55 / 45 | 93.5 | 89.4 | 67.7 | 38.0 |

Usando la mediana de los votos en lugar del promedio, Go sigue primero (92.3), seguido de Rust (91.0).

## Consecuencias

- Inventario se construirá en Go.
- Rust queda muy cerca: la diferencia medida es de 1.3 puntos.
- Antes de construirlo hay que hacer las pruebas que este benchmark no cubre ([resultados.md §6](../resultados.md#6-limitaciones-y-trabajo-futuro)):

  - reservas concurrentes contra PostgreSQL sin sobreventa;
  - corridas largas con los eventos de GC registrados;
  - un generador en otra máquina.
