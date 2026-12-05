package config

import (
	"strings"
	"testing"
	"time"
)

// entorno arma una función de lectura a partir de un mapa, para no tocar el entorno real
func entorno(valores map[string]string) func(string) string {
	return func(nombre string) string { return valores[nombre] }
}

// minimas devuelve solo las variables obligatorias con valores de prueba
func minimas() map[string]string {
	return map[string]string{
		"KEYCLOAK_TOKEN_URL":     "http://keycloak:8080/realms/ticketera/protocol/openid-connect/token",
		"REPORTES_CLIENT_ID":     "ticketera-reportes",
		"REPORTES_CLIENT_SECRET": "valor-de-prueba",
		"CATALOGO_BASE_URL":      "http://catalogo:18081/",
	}
}

// TestCargarConValoresPorDefecto revisa que con solo las obligatorias se llenen los defaults.
func TestCargarConValoresPorDefecto(t *testing.T) {
	cfg, err := Cargar(entorno(minimas()))
	if err != nil {
		t.Fatalf("no esperaba error: %v", err)
	}

	// aquí se revisa cada default
	if cfg.DireccionEscucha() != "127.0.0.1:18082" {
		t.Errorf("escucha = %q", cfg.DireccionEscucha())
	}
	if cfg.CatalogoBaseURL != "http://catalogo:18081" {
		t.Errorf("la barra final no se quitó: %q", cfg.CatalogoBaseURL)
	}
	if cfg.TimeoutKeycloak != 5*time.Second || cfg.TimeoutHTTP != 10*time.Second || cfg.PlazoCatalogo != 3*time.Second {
		t.Errorf("timeouts inesperados: %v %v %v", cfg.TimeoutKeycloak, cfg.TimeoutHTTP, cfg.PlazoCatalogo)
	}
	if cfg.MargenRenovacion != 30*time.Second {
		t.Errorf("margen = %v", cfg.MargenRenovacion)
	}
	if cfg.ZonaHoraria.String() != "America/Guatemala" {
		t.Errorf("zona = %v", cfg.ZonaHoraria)
	}
}

// TestCargarJuntaTodosLosErrores revisa que se reporten todas las variables faltantes juntas
func TestCargarJuntaTodosLosErrores(t *testing.T) {
	_, err := Cargar(entorno(map[string]string{}))
	if err == nil {
		t.Fatal("esperaba error por variables faltantes")
	}
	for _, nombre := range []string{"KEYCLOAK_TOKEN_URL", "REPORTES_CLIENT_ID", "REPORTES_CLIENT_SECRET", "CATALOGO_BASE_URL"} {
		if !strings.Contains(err.Error(), nombre) {
			t.Errorf("el error no menciona %s: %v", nombre, err)
		}
	}
}

// TestCargarRechazaValoresInvalidos prueba números, URLs, zonas y plazos mal puestos
func TestCargarRechazaValoresInvalidos(t *testing.T) {
	casos := map[string]map[string]string{
		"puerto no numérico":  {"REPORTES_HTTP_PORT": "abc"},
		"puerto fuera rango":  {"REPORTES_HTTP_PORT": "70000"},
		"timeout negativo":    {"HTTP_TIMEOUT_MS": "-5"},
		"url sin esquema":     {"CATALOGO_BASE_URL": "catalogo:18081"},
		"zona inexistente":    {"REPORTES_ZONA_HORARIA": "Marte/Base"},
		"plazo mayor timeout": {"CATALOGO_PLAZO_MS": "10000", "HTTP_TIMEOUT_MS": "5000"},
	}
	for nombre, cambios := range casos {
		t.Run(nombre, func(t *testing.T) {
			valores := minimas()
			for k, v := range cambios {
				valores[k] = v
			}
			if _, err := Cargar(entorno(valores)); err == nil {
				t.Fatal("esperaba error")
			}
		})
	}
}

// TestParaLogNoIncluyeSecret se asegura de que el secret nunca salga en los logs
func TestParaLogNoIncluyeSecret(t *testing.T) {
	cfg, err := Cargar(entorno(minimas()))
	if err != nil {
		t.Fatal(err)
	}
	for clave, valor := range cfg.ParaLog() {
		if s, ok := valor.(string); ok && strings.Contains(s, "valor-de-prueba") {
			t.Fatalf("el secret apareció en la clave %s", clave)
		}
	}
}
