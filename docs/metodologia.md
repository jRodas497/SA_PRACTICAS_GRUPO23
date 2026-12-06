# Metodología de medición — borrador para el equipo

Este documento prepara los acuerdos del benchmark de la práctica 2. Las
propuestas se deben confirmar con el equipo y, cuando corresponda, con el tutor.
Todavía no hay mediciones ni resultados oficiales registrados aquí.

## Objetivo y condiciones comunes

Comparar las cuatro implementaciones gRPC del servicio de consulta de eventos
(.NET Aspire 8/C#, Go, Rust y Spring Boot/Java). Todas deben usar el mismo
`proto/evento.proto`, los mismos 1,000 eventos cargados en memoria, reglas y
respuestas equivalentes. La base de datos no participa en el servicio medido.

El equipo debe usar la misma máquina y aplicar los mismos límites: 1 vCPU y
512 MB por contenedor. Antes de medir, comprobar con `docker inspect` que los
límites son efectivos; no basta con que estén escritos en Compose. Ejecutar un
servicio medido a la vez y registrar si otras cargas de la máquina interfieren.

## Escenarios requeridos

| Escenario | Condición del enunciado | Herramienta propuesta |
|---|---|---|
| Carga constante | 100 solicitudes concurrentes durante 60 segundos | ghz |
| Venta flash | Rampa de 0 a 500 usuarios virtuales | k6 gRPC |

Antes de medir, realizar 30 segundos de calentamiento separados de la medición.
Ejecutar tres repeticiones por escenario. No combinar muestras de warmup con
resultados medidos. La duración de la rampa flash no está fijada en el enunciado
transcrito: **60 segundos es una propuesta**, pendiente de acuerdo.

Antes de automatizar, acordar RPC y payload por escenario, deadlines, conexiones,
política de ritmo y ubicación del generador de carga. Los VUs, la concurrencia,
las iteraciones por segundo y las solicitudes por segundo son medidas distintas;
no intercambiarlas ni suponer que 500 VUs producen una tasa fija.

### Propuesta de cobertura

Medir ambos RPC por separado produciría 48 corridas medidas:
`4 lenguajes × 2 RPC × 2 escenarios × 3 repeticiones`. Si cada escenario medido
dura 60 s y cada calentamiento 30 s, las ventanas suman al menos 72 minutos, sin
contar arranque, reposo, preparación o reintentos. Es una propuesta de
planificación, no una exigencia textual ni duración final confirmada.

## Métricas y evidencias

| Métrica | Qué registrar |
|---|---|
| Latencia | p50, p95 y p99 por corrida, con unidad. |
| Throughput y errores | Solicitudes totales y exitosas por segundo, cantidad y porcentaje de errores, y estados gRPC. Definir el denominador. |
| CPU y memoria | Muestras con hora y fase en reposo y bajo carga; incluir unidad, límite y resumen. |
| Arranque | Tiempo desde inicio del contenedor hasta health gRPC `SERVING`; excluir construcción y descarga de imágenes. |
| Imagen | Tamaño de la imagen final y etiqueta exacta, con bytes y MiB. |

La propuesta para recursos es `docker stats`, con intervalo de muestreo fijo,
por ejemplo 1 s, y un período de reposo igual para todos, por ejemplo 10 s.
Estas duraciones deben acordarse. Medir el arranque con reloj monotónico,
intervalo de sondeo constante y timeout; registrar también los fallos.

Conservar por separado las tres repeticiones y todos los archivos crudos de ghz,
k6 y recursos, incluidos intentos fallidos identificados. Como resumen se
propone informar la mediana y el intervalo mínimo–máximo entre corridas, sin
llamar a la mediana de los p95 un p95 global. No generar resultados ficticios.

## Interfaz de integración por acordar

El integrante 2 prepara contrato, dataset y runner. El integrante 3 prepara k6 y
recolección; antes de implementar la integración, acordar:

- Archivo `.proto`, nombre completo de servicio y RPC, payloads y reglas de error.
- Ruta del JSON, hash SHA-256 y orden de los 50 eventos de `ListarEventos`.
- Puerto, nombre de servicio de health gRPC y modo de verificar `SERVING`.
- Parámetros de k6 y del recolector, inicio y fin de fases, señal de parada,
  identificador `run_id` y rutas de resultados.
- Versiones de herramientas y formato de archivos crudos; distinguir piloto de
  corridas oficiales, sin sobrescribir resultados.
- Cómo registrar hardware, límites efectivos, versión/commit, configuración,
  errores y posible saturación del generador.

## Preguntas para el tutor

- ¿Cuál es la duración esperada para la rampa de venta flash y debe incluir meseta?
- ¿Se espera medir ambos RPC por separado o se acepta otro patrón de carga?
- ¿Qué componentes específicos de Aspire 8 deben acompañar al servicio .NET?
- ¿A qué hora será la calificación presencial del viernes 11 de diciembre?

La nube y GraalVM son opcionales según el enunciado. Las menciones a K3S,
Terraform y Ansible pertenecen a un índice que no coincide con el contenido y
no se tratan aquí como requisitos confirmados.
