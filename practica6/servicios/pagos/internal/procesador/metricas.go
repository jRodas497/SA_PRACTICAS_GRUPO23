package procesador

import "sync/atomic"

// Metricas cuenta lo que hizo el procesador desde que arrancó; se ven en /estado. Son contadores en
// memoria para diagnosticar: la evidencia de cuántos cobros hubo es el registro de cobros
type Metricas struct {
	Mensajes               atomic.Int64 // mensajes recibidos (incluye reentregas)
	CobrosNuevos           atomic.Int64 // cobros registrados por primera vez
	Publicados             atomic.Int64 // PagoProcesado confirmados por Kafka (incluye reenvíos)
	Duplicados             atomic.Int64 // mensajes ignorados porque la clave ya tenía un resultado
	DLQ                    atomic.Int64 // mensajes enviados a la DLQ
	Confirmados            atomic.Int64 // offsets confirmados
	ConfirmacionesFallidas atomic.Int64 // commits que Kafka no aceptó
}

// Instantanea copia los contadores
func (m *Metricas) Instantanea() map[string]int64 {
	return map[string]int64{
		"mensajes":               m.Mensajes.Load(),
		"cobrosNuevos":           m.CobrosNuevos.Load(),
		"publicados":             m.Publicados.Load(),
		"duplicados":             m.Duplicados.Load(),
		"dlq":                    m.DLQ.Load(),
		"confirmados":            m.Confirmados.Load(),
		"confirmacionesFallidas": m.ConfirmacionesFallidas.Load(),
	}
}
