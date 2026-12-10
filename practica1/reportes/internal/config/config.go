// package config lee la configuración del servicio de reportes desde variables de entorno
package config

import (
	"errors"
	"fmt"
	"net/url"
	"strconv"
	"strings"
	"time"

	// base de zonas horarias para que funcione aunque la imagen no traiga tzdata
	_ "time/tzdata"
)

// Config guarda todos los valores que necesita el servicio para arrancar
type Config struct {
	DireccionHTTP string
	PuertoHTTP    int

	KeycloakTokenURL string
	ClientID         string
	ClientSecret     string

	CatalogoBaseURL string

	TimeoutKeycloak  time.Duration
	TimeoutHTTP      time.Duration
	PlazoCatalogo    time.Duration
	MargenRenovacion time.Duration

	ZonaHoraria *time.Location
}

// Cargar recibe una función para leer variables (os.Getenv en producción) y devuelve la configuración validada, o un error que junta todo lo que está mal de una vez.
func Cargar(leer func(string) string) (Config, error) {
	var errs []error
	cfg := Config{}

	// aquí se lee cada variable con su valor por defecto y voy acumulando errores
	cfg.DireccionHTTP = valorOPorDefecto(leer("REPORTES_HTTP_ADDRESS"), "127.0.0.1")
	cfg.PuertoHTTP = enteroPositivo(leer, "REPORTES_HTTP_PORT", 18082, &errs)
	if cfg.PuertoHTTP > 65535 {
		errs = append(errs, fmt.Errorf("REPORTES_HTTP_PORT fuera de rango: %d", cfg.PuertoHTTP))
	}

	cfg.KeycloakTokenURL = urlObligatoria(leer, "KEYCLOAK_TOKEN_URL", &errs)
	cfg.ClientID = obligatoria(leer, "REPORTES_CLIENT_ID", &errs)
	cfg.ClientSecret = obligatoria(leer, "REPORTES_CLIENT_SECRET", &errs)
	cfg.CatalogoBaseURL = strings.TrimRight(urlObligatoria(leer, "CATALOGO_BASE_URL", &errs), "/")

	cfg.TimeoutKeycloak = milisegundos(leer, "KEYCLOAK_TIMEOUT_MS", 5000, &errs)
	cfg.TimeoutHTTP = milisegundos(leer, "HTTP_TIMEOUT_MS", 10000, &errs)
	cfg.PlazoCatalogo = milisegundos(leer, "CATALOGO_PLAZO_MS", 3000, &errs)
	cfg.MargenRenovacion = time.Duration(enteroPositivo(leer, "TOKEN_REFRESH_MARGIN_SECONDS", 30, &errs)) * time.Second

	// el plazo que se le manda al catálogo tiene que caber dentro del timeout total del cliente
	if cfg.PlazoCatalogo > 0 && cfg.TimeoutHTTP > 0 && cfg.PlazoCatalogo >= cfg.TimeoutHTTP {
		errs = append(errs, errors.New("CATALOGO_PLAZO_MS debe ser menor que HTTP_TIMEOUT_MS"))
	}

	zona := valorOPorDefecto(leer("REPORTES_ZONA_HORARIA"), "America/Guatemala")
	loc, err := time.LoadLocation(zona)
	if err != nil {
		errs = append(errs, fmt.Errorf("REPORTES_ZONA_HORARIA inválida %q: %w", zona, err))
	}
	cfg.ZonaHoraria = loc

	if len(errs) > 0 {
		return Config{}, errors.Join(errs...)
	}
	return cfg, nil
}

// DireccionEscucha devuelve el host:puerto donde escucha el servidor HTTP
func (c Config) DireccionEscucha() string {
	return fmt.Sprintf("%s:%d", c.DireccionHTTP, c.PuertoHTTP)
}

// ParaLog devuelve la configuración lista para imprimir en logs, sin el secret
func (c Config) ParaLog() map[string]any {
	// no se incluye el ClientSecret aquí para que nunca termine en un log
	return map[string]any{
		"escucha":            c.DireccionEscucha(),
		"keycloak_token_url": c.KeycloakTokenURL,
		"client_id":          c.ClientID,
		"catalogo_base_url":  c.CatalogoBaseURL,
		"timeout_keycloak":   c.TimeoutKeycloak.String(),
		"timeout_http":       c.TimeoutHTTP.String(),
		"plazo_catalogo":     c.PlazoCatalogo.String(),
		"margen_renovacion":  c.MargenRenovacion.String(),
		"zona_horaria":       c.ZonaHoraria.String(),
	}
}

// valorOPorDefecto devuelve el valor sin espacios o el valor por defecto si viene vacío
func valorOPorDefecto(valor, porDefecto string) string {
	valor = strings.TrimSpace(valor)
	if valor == "" {
		return porDefecto
	}
	return valor
}

// obligatoria lee una variable que sí o sí tiene que venir
func obligatoria(leer func(string) string, nombre string, errs *[]error) string {
	valor := strings.TrimSpace(leer(nombre))
	if valor == "" {
		*errs = append(*errs, fmt.Errorf("falta la variable %s", nombre))
	}
	return valor
}

// urlObligatoria lee una variable obligatoria y valida que sea una URL http o https con host
func urlObligatoria(leer func(string) string, nombre string, errs *[]error) string {
	valor := obligatoria(leer, nombre, errs)
	if valor == "" {
		return ""
	}
	u, err := url.Parse(valor)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		*errs = append(*errs, fmt.Errorf("%s no es una URL http(s) válida: %q", nombre, valor))
	}
	return valor
}

// enteroPositivo lee un entero mayor que cero, o usa el valor por defecto si no viene.
func enteroPositivo(leer func(string) string, nombre string, porDefecto int, errs *[]error) int {
	valor := strings.TrimSpace(leer(nombre))
	if valor == "" {
		return porDefecto
	}
	n, err := strconv.Atoi(valor)
	if err != nil || n <= 0 {
		*errs = append(*errs, fmt.Errorf("%s debe ser un entero mayor que cero: %q", nombre, valor))
		return porDefecto
	}
	return n
}

// milisegundos lee un entero en milisegundos y lo convierte a time.Duration.
func milisegundos(leer func(string) string, nombre string, porDefecto int, errs *[]error) time.Duration {
	return time.Duration(enteroPositivo(leer, nombre, porDefecto, errs)) * time.Millisecond
}
