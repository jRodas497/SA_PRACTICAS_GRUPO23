// main arranca el servicio de consulta de eventos
package main

import (
	"log/slog"
	"os"

	"ticketera/eventos/internal/config"
)

// main carga la configuración y termina con código 1 si no es válida
func main() {
	registro := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	cfg, err := config.Cargar(os.Getenv)
	if err != nil {
		registro.Error("configuración inválida", "error", err)
		os.Exit(1)
	}

	registro.Info("configuración cargada", "puerto", cfg.Puerto, "rutaDatos", cfg.RutaDatos)
}
