package config

import (
	"strings"
	"testing"
	"time"
)

func entorno(v map[string]string) func(string) string {
	return func(nombre string) string { return v[nombre] }
}

func minimo() map[string]string {
	return map[string]string{
		"KAFKA_BOOTSTRAP_SERVERS": "ticketera-kafka-bootstrap:9092",
		"SCHEMA_REGISTRY_URL":     "http://apicurio-registry:8080/apis/ccompat/v7",
		"REDIS_ADDR":              "redis:6379",
	}
}

func TestValoresPorDefecto(t *testing.T) {
	cfg, err := Cargar(entorno(minimo()))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Grupo != "pagos" || cfg.TopicoOrdenes != "ordenes.creadas" || cfg.TopicoPagos != "pagos.procesados" ||
		cfg.TopicoDLQ != "ordenes.dlq" {
		t.Errorf("grupo o tópicos por defecto distintos de docs/contrato-integracion.md: %+v", cfg)
	}
	if cfg.RutaLedger != "/data/ledger.db" || cfg.DirEsquemas != "/app/schemas" || cfg.PuertoSalud != 8081 {
		t.Errorf("rutas o puerto por defecto inesperados: %+v", cfg)
	}
	if cfg.Lease != 30*time.Second || cfg.CobroPausaReintento != time.Second || cfg.CobroDemora != 0 {
		t.Errorf("duraciones por defecto inesperadas: %+v", cfg)
	}
	if cfg.CobroPrefijoFalla != "falla-cobro-" || cfg.CobroMontoMaximo != 10_000_000 {
		t.Errorf("cobro simulado por defecto inesperado: %+v", cfg)
	}
	if cfg.Failpoint != "" {
		t.Error("el failpoint debe estar deshabilitado por defecto")
	}
	if cfg.SubjectPagos() != "pagos.procesados-value" || cfg.SubjectDLQ() != "ordenes.dlq-value" {
		t.Errorf("subjects: %s %s", cfg.SubjectPagos(), cfg.SubjectDLQ())
	}
}

func TestListaDeBrokers(t *testing.T) {
	v := minimo()
	v["KAFKA_BOOTSTRAP_SERVERS"] = " a:9092, ,b:9092 "
	cfg, err := Cargar(entorno(v))
	if err != nil {
		t.Fatal(err)
	}
	if len(cfg.KafkaBrokers) != 2 || cfg.KafkaBrokers[0] != "a:9092" || cfg.KafkaBrokers[1] != "b:9092" {
		t.Errorf("brokers = %v", cfg.KafkaBrokers)
	}
}

func TestInformaTodasLasFallasJuntas(t *testing.T) {
	_, err := Cargar(entorno(map[string]string{
		"HEALTH_PORT":         "99999",
		"LEASE_PROCESAMIENTO": "1s",
		"COBRO_MONTO_MAXIMO":  "-1",
		"PAGOS_FAILPOINT":     "en-cualquier-lado",
	}))
	if err == nil {
		t.Fatal("se esperaba un error")
	}
	for _, nombre := range []string{"KAFKA_BOOTSTRAP_SERVERS", "SCHEMA_REGISTRY_URL", "REDIS_ADDR", "HEALTH_PORT",
		"LEASE_PROCESAMIENTO", "COBRO_MONTO_MAXIMO", "PAGOS_FAILPOINT"} {
		if !strings.Contains(err.Error(), nombre) {
			t.Errorf("el error no menciona %s: %v", nombre, err)
		}
	}
}

func TestFailpoint(t *testing.T) {
	v := minimo()
	v["PAGOS_FAILPOINT"] = FailpointDespuesDeCobro
	if _, err := Cargar(entorno(v)); err == nil || !strings.Contains(err.Error(), "PAGOS_FAILPOINT_CLAVE") {
		t.Errorf("un failpoint sin clave debe fallar: %v", err)
	}
	v["PAGOS_FAILPOINT_CLAVE"] = "dup-clave-0001"
	cfg, err := Cargar(entorno(v))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Failpoint != FailpointDespuesDeCobro || cfg.FailpointClave != "dup-clave-0001" {
		t.Errorf("failpoint = %q %q", cfg.Failpoint, cfg.FailpointClave)
	}

	sinPunto := minimo()
	sinPunto["PAGOS_FAILPOINT_CLAVE"] = "dup-clave-0001"
	if _, err := Cargar(entorno(sinPunto)); err == nil {
		t.Error("una clave sin failpoint debe fallar: probablemente falta PAGOS_FAILPOINT")
	}
}

func TestPrefijoFallaNinguno(t *testing.T) {
	v := minimo()
	v["COBRO_PREFIJO_FALLA"] = "ninguno"
	cfg, err := Cargar(entorno(v))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.CobroPrefijoFalla != "" {
		t.Errorf("ninguno debe desactivar las fallas programadas, quedó %q", cfg.CobroPrefijoFalla)
	}
}

func TestFallasControladas(t *testing.T) {
	v := minimo()
	if cfg, err := Cargar(entorno(v)); err != nil || cfg.FallaLatencia != 0 || cfg.FallaTasaErrores != 0 {
		t.Errorf("deben estar apagadas por defecto: %+v, %v", cfg, err)
	}
	v["FALLA_LATENCIA"], v["FALLA_TASA_ERRORES"] = "1500ms", "0.25"
	if cfg, err := Cargar(entorno(v)); err != nil || cfg.FallaLatencia != 1500*time.Millisecond || cfg.FallaTasaErrores != 0.25 {
		t.Errorf("cfg = %+v, %v", cfg, err)
	}
	for _, par := range [][2]string{{"FALLA_LATENCIA", "5s"}, {"FALLA_LATENCIA", "800"}, {"FALLA_TASA_ERRORES", "1.5"},
		{"FALLA_TASA_ERRORES", "-0.1"}, {"FALLA_TASA_ERRORES", "NaN"}, {"FALLA_TASA_ERRORES", "10%"}} {
		v := minimo()
		v[par[0]] = par[1]
		if _, err := Cargar(entorno(v)); err == nil || !strings.Contains(err.Error(), par[0]) {
			t.Errorf("%s=%s: error = %v", par[0], par[1], err)
		}
	}
}
