// aquí reportes levanta el Servicio de Reportes de la ticketera.
package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"ticketera/reportes/internal/config"
	"ticketera/reportes/internal/servidor"
)

// main carga la configuración, arranca el servidor HTTP y lo apaga ordenadamente con SIGTERM
func main() {
	// logs en JSON a stdout para que docker compose logs se puedan filtrar con jq
	log := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: nivelLog()}))

	cfg, err := config.Cargar(os.Getenv)
	if err != nil {
		log.Error("configuracion invalida", "error", err.Error())
		os.Exit(1)
	}
	log.Info("configuracion cargada", "config", cfg.ParaLog())

	// señales de docker stop y ctrl+c para cerrar bien
	ctx, cancelar := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancelar()

	srv := servidor.Nuevo(cfg.DireccionEscucha(), log)

	errServidor := make(chan error, 1)
	go func() {
		log.Info("servicio de reportes escuchando", "direccion", cfg.DireccionEscucha())
		errServidor <- srv.ListenAndServe()
	}()

	select {
	case err := <-errServidor:
		// si el puerto está ocupado o algo así, sale con error
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("el servidor se detuvo", "error", err.Error())
			os.Exit(1)
		}
	case <-ctx.Done():
		log.Info("apagando servicio de reportes")
		// aquí se esperan unos 10 segundos a las peticiones que estén en curso
		ctxApagado, cancelarApagado := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancelarApagado()
		if err := srv.Shutdown(ctxApagado); err != nil {
			log.Error("apagado forzado", "error", err.Error())
		}
	}
}

// nivelLog devuelve debug si REPORTES_LOG_LEVEL=debug e info en cualquier otro caso
func nivelLog() slog.Level {
	if os.Getenv("REPORTES_LOG_LEVEL") == "debug" {
		return slog.LevelDebug
	}
	return slog.LevelInfo
}
