// main es el comando que levanta el Servicio de Reportes de la ticketera
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"ticketera/reportes/internal/catalogo"
	"ticketera/reportes/internal/config"
	"ticketera/reportes/internal/reporte"
	"ticketera/reportes/internal/servidor"
	"ticketera/reportes/internal/token"
)

// main carga la configuración, arma el token, el cliente de catálogo y el reporte,
// arranca el servidor HTTP y lo apaga ordenadamente con SIGTERM
func main() {
	if len(os.Args) > 1 && os.Args[1] == "-healthcheck" {
		os.Exit(healthcheck())
	}

	log := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: nivelLog()}))

	cfg, err := config.Cargar(os.Getenv)
	if err != nil {
		log.Error("configuracion invalida", "error", err.Error())
		os.Exit(1)
	}
	log.Info("configuracion cargada", "config", cfg.ParaLog())

	ctx, cancelar := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancelar()

	tokens := token.Nuevo(token.Opciones{
		URLToken:     cfg.KeycloakTokenURL,
		ClientID:     cfg.ClientID,
		ClientSecret: cfg.ClientSecret,
		Timeout:      cfg.TimeoutKeycloak,
		Margen:       cfg.MargenRenovacion,
		Log:          log,
	})
	cliCatalogo := catalogo.Nuevo(catalogo.Opciones{
		BaseURL: cfg.CatalogoBaseURL,
		Tokens:  tokens,
		Timeout: cfg.TimeoutHTTP,
		Plazo:   cfg.PlazoCatalogo,
		Log:     log,
	})
	rep := reporte.Nuevo(cliCatalogo, cfg.ZonaHoraria, tokens.Solicitudes, log)

	srv := servidor.Nuevo(cfg.DireccionEscucha(), log, rep)

	errServidor := make(chan error, 1)
	go func() {
		log.Info("servicio de reportes escuchando", "direccion", cfg.DireccionEscucha())
		errServidor <- srv.ListenAndServe()
	}()

	select {
	case err := <-errServidor:
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("el servidor se detuvo", "error", err.Error())
			os.Exit(1)
		}
	case <-ctx.Done():
		log.Info("apagando servicio de reportes")
		ctxApagado, cancelarApagado := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancelarApagado()
		if err := srv.Shutdown(ctxApagado); err != nil {
			log.Error("apagado forzado", "error", err.Error())
		}
	}
}

// nivelLog devuelve debug si REPORTES_LOG_LEVEL=debug y info en cualquier otro caso
func nivelLog() slog.Level {
	if os.Getenv("REPORTES_LOG_LEVEL") == "debug" {
		return slog.LevelDebug
	}
	return slog.LevelInfo
}

// healthcheck llama a /health del propio servicio y devuelve 0 si respondió 200, o 1 si no
func healthcheck() int {
	puerto := os.Getenv("REPORTES_HTTP_PORT")
	if puerto == "" {
		puerto = "18082"
	}
	cliente := &http.Client{Timeout: 2 * time.Second}
	resp, err := cliente.Get("http://127.0.0.1:" + puerto + "/health")
	if err != nil {
		fmt.Fprintln(os.Stderr, "healthcheck fallo:", err)
		return 1
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		fmt.Fprintln(os.Stderr, "healthcheck status:", resp.StatusCode)
		return 1
	}
	return 0
}
