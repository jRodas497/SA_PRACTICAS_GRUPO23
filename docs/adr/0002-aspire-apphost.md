# ADR 0002: .NET "Aspire 8" y AppHost

Estado: **aceptado.** El 10/12/2026 el auxiliar confirmo que no es necesario incluir AppHost ni ServiceDefaults.

## Contexto

El enunciado dice ".NET Aspire 8 (C#)" y "dotnet publish como contenedor o Dockerfile multi-stage". No precisa si la solucion debe incluir proyectos `AppHost`/`ServiceDefaults`, asi que se le pregunto al auxiliar.

## Decision

Servicio ASP.NET Core gRPC sobre .NET 8, empaquetado con Dockerfile multi-stage, **sin** AppHost ni ServiceDefaults.

## Razones

- El AppHost orquesta procesos y contenedores en desarrollo (dashboard, DCP) y alteraria el entorno de medicion.
- Docker Compose es obligatorio y es el orquestador de las mediciones.
- ServiceDefaults agrega telemetria y resiliencia que las otras tres implementaciones no tienen, y romperia la logica identica.
