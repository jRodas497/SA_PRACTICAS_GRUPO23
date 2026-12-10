// config lee la configuración del servicio desde variables de entorno
package config

import (
	"fmt"
	"strconv"
	"strings"
)

// PuertoPorDefecto es el puerto gRPC que se usa si GRPC_PORT no está definida
const PuertoPorDefecto = 50051

// RutaDatosPorDefecto es la ubicación del JSON de eventos si EVENTOS_PATH no está definida
const RutaDatosPorDefecto = "/data/eventos.json"

// Config reúne los valores que necesita el servicio para arrancar
type Config struct {
	Puerto    int
	RutaDatos string
}

// Cargar recibe la función que lee las variables y devuelve la configuración validada
func Cargar(leer func(string) string) (Config, error) {
	cfg := Config{Puerto: PuertoPorDefecto, RutaDatos: RutaDatosPorDefecto}

	if valor := strings.TrimSpace(leer("GRPC_PORT")); valor != "" {
		puerto, err := strconv.Atoi(valor)
		if err != nil || puerto < 1 || puerto > 65535 {
			return Config{}, fmt.Errorf("GRPC_PORT debe ser un número entre 1 y 65535, se recibió %q", valor)
		}
		cfg.Puerto = puerto
	}

	if valor := strings.TrimSpace(leer("EVENTOS_PATH")); valor != "" {
		cfg.RutaDatos = valor
	}

	return cfg, nil
}
