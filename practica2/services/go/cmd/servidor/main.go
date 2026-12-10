// main arranca el servicio de consulta de eventos
package main

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"syscall"
	"time"

	"google.golang.org/grpc"

	"ticketera/eventos/gen/ticketerav1"
	"ticketera/eventos/internal/config"
	"ticketera/eventos/internal/eventos"
	"ticketera/eventos/internal/servicio"
	"ticketera/eventos/internal/servidor"
)

// plazoDeCierre es el tiempo máximo que se espera a las solicitudes en curso al cerrar
const plazoDeCierre = 5 * time.Second

// main prepara el servidor gRPC, lo ejecuta hasta recibir una señal y sale con código 1 si falla
func main() {
	registro := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	cfg, err := config.Cargar(os.Getenv)
	if err != nil {
		registro.Error("configuración inválida", "error", err)
		os.Exit(1)
	}

	repositorio, err := eventos.Cargar(cfg.RutaDatos)
	if err != nil {
		registro.Error("no se pudieron cargar los eventos", "error", err)
		os.Exit(1)
	}

	ctx, liberar := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer liberar()

	escucha, err := net.Listen("tcp", fmt.Sprintf(":%d", cfg.Puerto))
	if err != nil {
		registro.Error("no se pudo abrir el puerto", "puerto", cfg.Puerto, "error", err)
		os.Exit(1)
	}

	srv := grpc.NewServer()
	ticketerav1.RegisterEventoServiceServer(srv, servicio.Nuevo(repositorio))
	salud := servidor.RegistrarSalud(srv)

	registro.Info("servidor iniciado", "puerto", cfg.Puerto, "rutaDatos", cfg.RutaDatos, "eventos", repositorio.Total())
	if err := servidor.Ejecutar(ctx, escucha, srv, salud, plazoDeCierre); err != nil {
		registro.Error("fallo del servidor", "error", err)
		os.Exit(1)
	}
	registro.Info("servidor detenido")
}
