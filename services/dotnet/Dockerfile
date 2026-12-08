# Contexto de build: RAIZ del repositorio.
#   docker build -f services/dotnet/Dockerfile -t ticketera/eventos-dotnet:1.0.0 .
#   docker build -f services/dotnet/Dockerfile --target test .     # ejecuta xUnit
ARG SDK_IMAGE=mcr.microsoft.com/dotnet/sdk:8.0.404
ARG RUNTIME_IMAGE=mcr.microsoft.com/dotnet/aspnet:8.0.11-jammy-chiseled

FROM ${SDK_IMAGE} AS build
WORKDIR /repo
COPY proto/ proto/
COPY services/dotnet/global.json services/dotnet/
COPY services/dotnet/src/ services/dotnet/src/
RUN dotnet restore services/dotnet/src/Ticketera.Eventos/Ticketera.Eventos.csproj
RUN dotnet publish services/dotnet/src/Ticketera.Eventos/Ticketera.Eventos.csproj \
    -c Release -o /out --no-restore -p:UseAppHost=false

FROM build AS test
COPY data/ data/
COPY services/dotnet/tests/ services/dotnet/tests/
RUN dotnet test services/dotnet/tests/Ticketera.Eventos.Tests/Ticketera.Eventos.Tests.csproj -c Release

# Imagen final: runtime ASP.NET "chiseled" (sin shell, sin gestor de paquetes), usuario no root.
FROM ${RUNTIME_IMAGE} AS final
ARG VERSION=1.0.0
LABEL org.opencontainers.image.title="ticketera-eventos-dotnet" \
      org.opencontainers.image.version="${VERSION}"
WORKDIR /app
COPY --from=build /out/ .
ENV GRPC_PORT=50051 \
    EVENTOS_PATH=/data/eventos.json \
    DOTNET_gcServer=0 \
    DOTNET_TieredPGO=1 \
    ASPNETCORE_HTTP_PORTS=
EXPOSE 50051
USER 1654
ENTRYPOINT ["dotnet", "Ticketera.Eventos.dll"]
