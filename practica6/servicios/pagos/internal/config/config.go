// Package config lee la configuración del consumidor de pagos desde variables de entorno.
// Los nombres y valores por defecto comunes son los de docs/contrato-integracion.md; los propios de Pagos
// están en servicios/pagos/README.md
package config

import (
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"
)

// Puntos de falla que acepta PAGOS_FAILPOINT; se repiten aquí para validar sin depender del procesador
const (
	FailpointAntesDeCobro   = "antes-de-cobro"
	FailpointDespuesDeCobro = "despues-de-cobro"
	FailpointAntesDeCommit  = "antes-de-commit"
)

// maxFallaLatencia queda por debajo del lease mínimo (5 s): el lease no vence durante la espera de un cobro
const maxFallaLatencia = 4 * time.Second

// sinPrefijoFalla desactiva las fallas programadas del cobro simulado
const sinPrefijoFalla = "ninguno"

// Config reúne todo lo que el consumidor necesita para arrancar
type Config struct {
	// Conexiones
	KafkaBrokers []string
	RegistryURL  string
	RedisAddr    string

	// Kafka
	Grupo         string
	TopicoOrdenes string
	TopicoPagos   string
	TopicoDLQ     string

	// Registro de cobros y esquemas
	RutaLedger  string
	DirEsquemas string

	// Salud
	PuertoSalud int

	// Idempotencia: duración del lease de procesamiento en Redis (la clave de 24 h no es configurable)
	Lease time.Duration

	// Cobro simulado
	CobroMontoMaximo    int64
	CobroPrefijoFalla   string
	CobroDemora         time.Duration
	CobroPausaReintento time.Duration

	// Fallas controladas para las demostraciones; en cero están apagadas
	FallaLatencia    time.Duration
	FallaTasaErrores float64

	// Failpoint de laboratorio; vacío lo deshabilita
	Failpoint      string
	FailpointClave string
}

// Cargar recibe la función que lee las variables (os.Getenv) y devuelve la configuración validada.
// Si hay varias variables inválidas, el error las lista todas
func Cargar(leer func(string) string) (Config, error) {
	l := lector{leer: leer}
	cfg := Config{
		KafkaBrokers:  l.lista("KAFKA_BOOTSTRAP_SERVERS"),
		RegistryURL:   l.obligatoria("SCHEMA_REGISTRY_URL"),
		RedisAddr:     l.obligatoria("REDIS_ADDR"),
		Grupo:         l.texto("KAFKA_GROUP_ID", "pagos"),
		TopicoOrdenes: l.texto("TOPICO_ORDENES_CREADAS", "ordenes.creadas"),
		TopicoPagos:   l.texto("TOPICO_PAGOS_PROCESADOS", "pagos.procesados"),
		TopicoDLQ:     l.texto("TOPICO_ORDENES_DLQ", "ordenes.dlq"),
		RutaLedger:    l.texto("PAYMENT_LEDGER_PATH", "/data/ledger.db"),
		DirEsquemas:   l.texto("ESQUEMAS_DIR", "/app/schemas"),
		PuertoSalud:   l.puerto("HEALTH_PORT", 8081),

		Lease: l.duracion("LEASE_PROCESAMIENTO", 30*time.Second, 5*time.Second),

		CobroMontoMaximo:    l.entero("COBRO_MONTO_MAXIMO", 10_000_000),
		CobroPrefijoFalla:   l.texto("COBRO_PREFIJO_FALLA", "falla-cobro-"),
		CobroDemora:         l.duracion("COBRO_DEMORA", 0, 0),
		CobroPausaReintento: l.duracion("COBRO_PAUSA_REINTENTO", time.Second, 0),

		FallaLatencia:    l.duracion("FALLA_LATENCIA", 0, 0),
		FallaTasaErrores: l.fraccion("FALLA_TASA_ERRORES"),

		Failpoint:      l.texto("PAGOS_FAILPOINT", ""),
		FailpointClave: l.texto("PAGOS_FAILPOINT_CLAVE", ""),
	}
	if len(cfg.KafkaBrokers) == 0 {
		l.fallas = append(l.fallas, "KAFKA_BOOTSTRAP_SERVERS es obligatoria (por ejemplo ticketera-kafka-bootstrap:9092)")
	}
	if cfg.FallaLatencia > maxFallaLatencia {
		l.fallas = append(l.fallas, fmt.Sprintf("FALLA_LATENCIA debe ser de %s como máximo", maxFallaLatencia))
	}
	if cfg.CobroPrefijoFalla == sinPrefijoFalla {
		cfg.CobroPrefijoFalla = ""
	}
	switch cfg.Failpoint {
	case "":
		if cfg.FailpointClave != "" {
			l.fallas = append(l.fallas, "PAGOS_FAILPOINT_CLAVE no sirve sin PAGOS_FAILPOINT")
		}
	case FailpointAntesDeCobro, FailpointDespuesDeCobro, FailpointAntesDeCommit:
		if cfg.FailpointClave == "" {
			l.fallas = append(l.fallas, "PAGOS_FAILPOINT necesita PAGOS_FAILPOINT_CLAVE con la idempotencyKey a la que aplica")
		}
	default:
		l.fallas = append(l.fallas, fmt.Sprintf("PAGOS_FAILPOINT debe ser %s, %s o %s; se recibió %q",
			FailpointAntesDeCobro, FailpointDespuesDeCobro, FailpointAntesDeCommit, cfg.Failpoint))
	}
	if len(l.fallas) > 0 {
		return Config{}, errors.New("configuración inválida: " + strings.Join(l.fallas, "; "))
	}
	return cfg, nil
}

// SubjectPagos es el subject del Registry de PagoProcesado (estrategia por tópico)
func (c Config) SubjectPagos() string { return c.TopicoPagos + "-value" }

// SubjectDLQ es el subject del Registry de OrdenDLQ
func (c Config) SubjectDLQ() string { return c.TopicoDLQ + "-value" }

// lector acumula las fallas para informarlas juntas
type lector struct {
	leer   func(string) string
	fallas []string
}

func (l *lector) texto(nombre, porDefecto string) string {
	if v := strings.TrimSpace(l.leer(nombre)); v != "" {
		return v
	}
	return porDefecto
}

func (l *lector) obligatoria(nombre string) string {
	v := strings.TrimSpace(l.leer(nombre))
	if v == "" {
		l.fallas = append(l.fallas, nombre+" es obligatoria")
	}
	return v
}

func (l *lector) lista(nombre string) []string {
	var r []string
	for _, v := range strings.Split(l.leer(nombre), ",") {
		if v = strings.TrimSpace(v); v != "" {
			r = append(r, v)
		}
	}
	return r
}

func (l *lector) puerto(nombre string, porDefecto int) int {
	v := strings.TrimSpace(l.leer(nombre))
	if v == "" {
		return porDefecto
	}
	n, err := strconv.Atoi(v)
	if err != nil || n < 1 || n > 65535 {
		l.fallas = append(l.fallas, fmt.Sprintf("%s debe ser un número entre 1 y 65535, se recibió %q", nombre, v))
		return porDefecto
	}
	return n
}

func (l *lector) entero(nombre string, porDefecto int64) int64 {
	v := strings.TrimSpace(l.leer(nombre))
	if v == "" {
		return porDefecto
	}
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil || n < 1 {
		l.fallas = append(l.fallas, fmt.Sprintf("%s debe ser un entero mayor que 0, se recibió %q", nombre, v))
		return porDefecto
	}
	return n
}

// fraccion lee un número entre 0 y 1; vacío es 0
func (l *lector) fraccion(nombre string) float64 {
	v := strings.TrimSpace(l.leer(nombre))
	if v == "" {
		return 0
	}
	n, err := strconv.ParseFloat(v, 64)
	if err != nil || !(n >= 0 && n <= 1) { // la negación también descarta NaN
		l.fallas = append(l.fallas, fmt.Sprintf("%s debe ser un número entre 0 y 1, se recibió %q", nombre, v))
		return 0
	}
	return n
}

func (l *lector) duracion(nombre string, porDefecto, minimo time.Duration) time.Duration {
	v := strings.TrimSpace(l.leer(nombre))
	if v == "" {
		return porDefecto
	}
	d, err := time.ParseDuration(v)
	if err != nil || d < minimo {
		l.fallas = append(l.fallas, fmt.Sprintf("%s debe ser una duración de Go (por ejemplo 30s) de al menos %s, se recibió %q",
			nombre, minimo, v))
		return porDefecto
	}
	return d
}
