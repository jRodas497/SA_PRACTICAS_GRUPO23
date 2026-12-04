# ADR-001 — Transporte de comunicación entre servicios

**Fecha:** 03/12/2026  
**Estado:** Aceptado provisionalmente, pendiente de confirmación del tutor.

## Contexto

El enunciado original establece gRPC y Protocol Buffers como mecanismos de comunicación. Sin embargo, la versión actualizada establece HTTP en la descripción y alcance del sistema, conservando referencias a gRPC en los entregables y criterios de evaluación.

## Alternativas consideradas

- gRPC con Protocol Buffers.
- HTTP REST con JSON.
- Implementación simultánea de ambos mecanismos.

## Decisión

Implementar HTTP REST con JSON como mecanismo principal de comunicación entre el frontend, Catálogo y Reportes.

La lógica de negocio, persistencia y seguridad deberá mantenerse desacoplada de la capa de transporte, permitiendo incorporar gRPC posteriormente si fuera necesario.

Se conservará el archivo `catalogo.proto` mientras se confirma su obligatoriedad.

## Justificación

- Alineación con la descripción y alcance actualizados.
- Menor complejidad de integración con el frontend.
- Facilidad para realizar pruebas mediante Postman.
- Reutilización de la lógica de negocio existente.
- Reducción del esfuerzo de implementación.

## Consecuencias

- La comunicación utilizará solicitudes HTTP y cuerpos JSON.
- Los tokens JWT se enviarán mediante el encabezado Authorization Bearer.
- La autenticación inválida responderá con HTTP 401.
- Los permisos insuficientes responderán con HTTP 403.
- Se implementarán timeouts para controlar los tiempos de respuesta.
- Existe el riesgo de que la rúbrica definitiva todavía exija gRPC.

## Condición de revisión

La decisión deberá revisarse cuando el tutor confirme el protocolo y formato de contrato obligatorios.
