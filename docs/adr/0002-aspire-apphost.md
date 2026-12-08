# ADR 0002: .NET "Aspire 8" y AppHost

Estado: DUDA ABIERTA sin resolver. Decision provisional.

El enunciado dice ".NET Aspire 8 (C#)" y "dotnet publish como contenedor o Dockerfile multi-stage". No precisa si la solucion debe incluir proyectos `AppHost`/`ServiceDefaults`.

Decision provisional: servicio ASP.NET Core gRPC sobre .NET 8, **sin** AppHost ni ServiceDefaults. Razones: el AppHost orquesta procesos/contenedores en desarrollo (dashboard, DCP) y alteraria el entorno de medicion; Docker Compose es obligatorio y es el orquestador de las mediciones; ServiceDefaults agrega telemetria/resiliencia que las otras tres implementaciones no tienen (violaria "logica identica").
Este diseno **no** se declara equivalente automaticamente a "Aspire 8". Si el tutor exige AppHost/ServiceDefaults, se anade un proyecto AppHost aparte, fuera del camino medido, y el servicio se mantiene sin ServiceDefaults en la imagen medida.

Pregunta para resolver sería: "Para .NET basta un servicio ASP.NET Core (.NET 8) gRPC empaquetado, o debe incluirse AppHost/ServiceDefaults de Aspire?"
