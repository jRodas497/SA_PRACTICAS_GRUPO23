package config

import "testing"

// lector devuelve una función de lectura basada en un mapa
func lector(valores map[string]string) func(string) string {
	return func(clave string) string { return valores[clave] }
}

// TestCargar revisa los valores por defecto y los definidos por variables
func TestCargar(t *testing.T) {
	casos := []struct {
		nombre   string
		valores  map[string]string
		esperado Config
	}{
		{
			nombre:   "sin variables",
			valores:  map[string]string{},
			esperado: Config{Puerto: PuertoPorDefecto, RutaDatos: RutaDatosPorDefecto},
		},
		{
			nombre:   "con variables",
			valores:  map[string]string{"GRPC_PORT": "6000", "EVENTOS_PATH": "/tmp/eventos.json"},
			esperado: Config{Puerto: 6000, RutaDatos: "/tmp/eventos.json"},
		},
		{
			nombre:   "con espacios",
			valores:  map[string]string{"GRPC_PORT": " 6000 ", "EVENTOS_PATH": "  "},
			esperado: Config{Puerto: 6000, RutaDatos: RutaDatosPorDefecto},
		},
	}

	for _, caso := range casos {
		t.Run(caso.nombre, func(t *testing.T) {
			obtenido, err := Cargar(lector(caso.valores))
			if err != nil {
				t.Fatalf("error inesperado: %v", err)
			}
			if obtenido != caso.esperado {
				t.Fatalf("se obtuvo %+v, se esperaba %+v", obtenido, caso.esperado)
			}
		})
	}
}

// TestCargarPuertoInvalido revisa que se rechacen los puertos fuera de rango o no numéricos
func TestCargarPuertoInvalido(t *testing.T) {
	for _, valor := range []string{"abc", "0", "-1", "65536"} {
		t.Run(valor, func(t *testing.T) {
			if _, err := Cargar(lector(map[string]string{"GRPC_PORT": valor})); err == nil {
				t.Fatalf("se esperaba error con GRPC_PORT=%q", valor)
			}
		})
	}
}
