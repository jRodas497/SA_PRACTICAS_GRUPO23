package observabilidad

import (
	"net/http"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
	"github.com/prometheus/client_golang/prometheus/promhttp"

	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/procesador"
)

// MetodoProcesarOrden es el único valor de la etiqueta method: Pagos no atiende gRPC, su "petición" es un
// intento de procesar un mensaje de ordenes.creadas
const MetodoProcesarOrden = "ProcesarOrden"

// Buckets de duración en segundos, iguales en los tres servicios para poder sumar los histogramas
var Buckets = []float64{0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10}

// Metricas son las métricas de Prometheus de Pagos. Ninguna etiqueta lleva ids: cada valor distinto crea una
// serie nueva, y los ids van en los logs y las trazas
type Metricas struct {
	registro   *prometheus.Registry
	peticiones *prometheus.CounterVec
	duracion   *prometheus.HistogramVec
	aprobados  prometheus.Counter
	rechazados prometheus.Counter
	exportados *prometheus.CounterVec
}

// NuevasMetricas crea y registra las métricas. Las series empiezan en cero: así increase() y rate() ven
// también el primer error
func NuevasMetricas(servicio string) *Metricas {
	fijas := prometheus.Labels{"service": servicio}
	m := &Metricas{
		registro: prometheus.NewRegistry(),
		peticiones: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "ticketera_requests_total", ConstLabels: fijas,
			Help: "Peticiones atendidas por método y código. En Pagos, cada intento de procesar un mensaje de Kafka.",
		}, []string{"method", "code"}),
		duracion: prometheus.NewHistogramVec(prometheus.HistogramOpts{
			Name: "ticketera_request_duration_seconds", ConstLabels: fijas, Buckets: Buckets,
			Help: "Duración de cada petición en segundos, por método y código.",
		}, []string{"method", "code"}),
		aprobados: prometheus.NewCounter(prometheus.CounterOpts{
			Name: "ticketera_payments_approved_total", ConstLabels: fijas,
			Help: "Pagos aprobados; una orden repetida no cuenta otra vez.",
		}),
		rechazados: prometheus.NewCounter(prometheus.CounterOpts{
			Name: "ticketera_payments_rejected_total", ConstLabels: fijas,
			Help: "Pagos rechazados por la pasarela simulada; una orden repetida no cuenta otra vez.",
		}),
		exportados: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "ticketera_trace_exports_total", ConstLabels: fijas,
			Help: "Lotes de spans enviados al Collector, por resultado (ok o error).",
		}, []string{"result"}),
	}
	for _, codigo := range procesador.Codigos {
		m.peticiones.WithLabelValues(MetodoProcesarOrden, codigo)
		m.duracion.WithLabelValues(MetodoProcesarOrden, codigo)
	}
	m.exportados.WithLabelValues("ok")
	m.exportados.WithLabelValues("error")
	m.registro.MustRegister(m.peticiones, m.duracion, m.aprobados, m.rechazados, m.exportados,
		collectors.NewGoCollector(), collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}))
	return m
}

// Peticion cuenta un intento terminado y su duración
func (m *Metricas) Peticion(codigo string, duracion time.Duration) {
	m.peticiones.WithLabelValues(MetodoProcesarOrden, codigo).Inc()
	m.duracion.WithLabelValues(MetodoProcesarOrden, codigo).Observe(duracion.Seconds())
}

// Pago cuenta un cobro nuevo según su estado
func (m *Metricas) Pago(estado string) {
	switch estado {
	case eventos.PagoAprobado:
		m.aprobados.Inc()
	case eventos.PagoRechazado:
		m.rechazados.Inc()
	}
}

// Exportacion cuenta un lote de spans enviado al Collector
func (m *Metricas) Exportacion(err error) {
	if err != nil {
		m.exportados.WithLabelValues("error").Inc()
		return
	}
	m.exportados.WithLabelValues("ok").Inc()
}

// Handler responde GET /metrics
func (m *Metricas) Handler() http.Handler {
	return promhttp.HandlerFor(m.registro, promhttp.HandlerOpts{})
}
