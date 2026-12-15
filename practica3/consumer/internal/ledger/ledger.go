// Package ledger es el registro durable de cobros del consumidor: un archivo bbolt (B+tree transaccional,
// Go puro) en el volumen pagos-ledger (PAYMENT_LEDGER_PATH=/data/ledger.db).
//
// Es la prueba de que una orden se cobró y la última defensa contra un cobro doble:
//
//   - cubeta cobros: clave ordenId → cobro (JSON). Una orden tiene a lo sumo un cobro.
//   - cubeta claves: clave idempotencyKey → ordenId. Índice único: una clave tiene a lo sumo una orden.
//   - cubeta fallos: clave idempotencyKey → intentos fallidos y si la orden terminó en la DLQ.
//   - cubeta failpoints: failpoints de laboratorio ya activados.
//
// El cobro simulado se decide y se registra en la misma transacción de escritura, junto con su evento
// pendiente de publicar (publicado = false). bbolt hace fsync al confirmar cada transacción y solo deja abrir
// el archivo a un proceso escritor (flock exclusivo): el Deployment tiene una réplica y estrategia Recreate,
// y si apareciera un segundo proceso esperaría en Abrir sin escribir
package ledger

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"time"

	bolt "go.etcd.io/bbolt"

	"ticketera/pagos/internal/eventos"
)

// ErrConflicto indica que el registro ya tiene esta clave o este ordenId con otros datos
var ErrConflicto = errors.New("el registro de cobros tiene esta clave u orden con otros datos")

// ErrOcupado indica que otro proceso tiene abierto el registro para escribir
var ErrOcupado = errors.New("otro proceso tiene abierto el registro de cobros")

var (
	cubetaCobros     = []byte("cobros")
	cubetaClaves     = []byte("claves")
	cubetaFallos     = []byte("fallos")
	cubetaFailpoints = []byte("failpoints")
)

// Origen es el mensaje de Kafka que produjo el cobro
type Origen struct {
	Topico    string `json:"topico"`
	Particion int32  `json:"particion"`
	Offset    int64  `json:"offset"`
}

// Cobro es el resultado del cobro simulado de una orden
type Cobro struct {
	OrdenID        string  `json:"ordenId"`
	IdempotencyKey string  `json:"idempotencyKey"`
	Huella         string  `json:"huella"`
	PagoID         string  `json:"pagoId"`
	Estado         string  `json:"estado"`
	Motivo         *string `json:"motivo"`
	Monto          int64   `json:"monto"`
	Moneda         string  `json:"moneda"`
	Fecha          string  `json:"fecha"`
	Intento        int     `json:"intento"`
	Origen         Origen  `json:"origen"`
	Publicado      bool    `json:"publicado"`
	FechaPublicado *string `json:"fechaPublicado"`
}

// Fallos son los intentos fallidos de una orden y si terminó en la DLQ
type Fallos struct {
	IdempotencyKey string `json:"idempotencyKey"`
	OrdenID        string `json:"ordenId"`
	Huella         string `json:"huella"`
	Intentos       int    `json:"intentos"`
	UltimoError    string `json:"ultimoError"`
	EnDLQ          bool   `json:"enDLQ"`
	Fecha          string `json:"fecha"`
}

// Situacion es lo que el registro sabe de una clave
type Situacion struct {
	Cobro  *Cobro
	Fallos *Fallos
}

// Coincide dice si lo registrado es de esta clave, esta orden y estos datos
func (s Situacion) Coincide(clave, ordenID, huella string) bool {
	if c := s.Cobro; c != nil && (c.IdempotencyKey != clave || c.OrdenID != ordenID || c.Huella != huella) {
		return false
	}
	if f := s.Fallos; f != nil && (f.IdempotencyKey != clave || f.OrdenID != ordenID || f.Huella != huella) {
		return false
	}
	return true
}

// ResultadoCobro es lo que devuelve un intento de cobro. Falla distinto de nil es una falla técnica del
// cobro, que cuenta como intento; Estado y Motivo son el resultado de negocio (APROBADO o RECHAZADO)
type ResultadoCobro struct {
	Estado string
	Motivo *string
	Falla  error
}

// CobrarFunc hace el cobro del intento indicado (1, 2, 3...). Un error distinto de nil cancela el intento
// sin registrarlo: el cobro no ocurrió
type CobrarFunc func(ctx context.Context, intento int) (ResultadoCobro, error)

// Intento es el resultado de IntentarCobro
type Intento struct {
	Cobro       *Cobro // el cobro registrado: nuevo si Nuevo, o el que ya existía
	Nuevo       bool
	Falla       error  // el intento falló; Intentos ya lo cuenta
	Intentos    int    // fallas registradas para la clave
	UltimoError string // descripción de la última falla registrada
	Agotado     bool   // ya había maxIntentos fallas: no se intentó
	EnDLQ       bool   // la orden ya se envió a la DLQ: no se intentó
}

// Ledger es el registro de cobros
type Ledger struct {
	db    *bolt.DB
	reloj func() time.Time
}

// Abrir abre (o crea) el registro para escribir. Si otro proceso lo tiene abierto (un pod viejo que todavía
// no termina, o una segunda réplica), espera reintentando cada pausa, avisando con avisar, hasta lograrlo o
// hasta que se cancele ctx
func Abrir(ctx context.Context, ruta string, pausa time.Duration, avisar func()) (*Ledger, error) {
	if err := os.MkdirAll(filepath.Dir(ruta), 0o755); err != nil {
		return nil, fmt.Errorf("crear la carpeta del registro de cobros: %w", err)
	}
	for {
		db, err := bolt.Open(ruta, 0o600, &bolt.Options{Timeout: pausa})
		if err == nil {
			l := &Ledger{db: db, reloj: time.Now}
			if err := l.crearCubetas(); err != nil {
				db.Close()
				return nil, err
			}
			return l, nil
		}
		if !errors.Is(err, bolt.ErrTimeout) {
			return nil, fmt.Errorf("abrir el registro de cobros %s: %w", ruta, err)
		}
		if avisar != nil {
			avisar()
		}
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
	}
}

// AbrirLectura abre el registro sin poder escribirlo. Solo funciona con el consumidor detenido: mientras
// corre, el consumidor tiene el archivo y la herramienta cobros le pregunta por HTTP
func AbrirLectura(ruta string) (*Ledger, error) {
	if _, err := os.Stat(ruta); err != nil {
		return nil, fmt.Errorf("no se puede abrir el registro de cobros: %w", err)
	}
	db, err := bolt.Open(ruta, 0o600, &bolt.Options{ReadOnly: true, Timeout: 2 * time.Second})
	if errors.Is(err, bolt.ErrTimeout) {
		return nil, fmt.Errorf("%w; consulte al consumidor por HTTP (cobros sin --ledger)", ErrOcupado)
	}
	if err != nil {
		return nil, fmt.Errorf("abrir el registro de cobros %s: %w", ruta, err)
	}
	return &Ledger{db: db, reloj: time.Now}, nil
}

func (l *Ledger) crearCubetas() error {
	return l.db.Update(func(tx *bolt.Tx) error {
		for _, c := range [][]byte{cubetaCobros, cubetaClaves, cubetaFallos, cubetaFailpoints} {
			if _, err := tx.CreateBucketIfNotExists(c); err != nil {
				return fmt.Errorf("crear la cubeta %s: %w", c, err)
			}
		}
		return nil
	})
}

// Close cierra el archivo y suelta el bloqueo
func (l *Ledger) Close() error { return l.db.Close() }

// Consultar devuelve lo registrado para la clave o el ordenId. ErrConflicto si la clave y el ordenId
// apuntan a cobros distintos
func (l *Ledger) Consultar(_ context.Context, clave, ordenID string) (Situacion, error) {
	var s Situacion
	err := l.db.View(func(tx *bolt.Tx) error {
		var err error
		s, err = consultar(tx, clave, ordenID)
		return err
	})
	return s, err
}

func consultar(tx *bolt.Tx, clave, ordenID string) (Situacion, error) {
	var s Situacion
	cobros, err := cobrosDe(tx, clave, ordenID)
	if err != nil {
		return s, err
	}
	if len(cobros) > 1 {
		return s, ErrConflicto
	}
	if len(cobros) == 1 {
		s.Cobro = &cobros[0]
	}
	if clave != "" {
		if v := tx.Bucket(cubetaFallos).Get([]byte(clave)); v != nil {
			var f Fallos
			if err := json.Unmarshal(v, &f); err != nil {
				return s, fmt.Errorf("leer los fallos de %s: %w", clave, err)
			}
			s.Fallos = &f
		}
	}
	return s, nil
}

// cobrosDe devuelve los cobros distintos que se alcanzan por el ordenId o por la clave (0, 1 o 2)
func cobrosDe(tx *bolt.Tx, clave, ordenID string) ([]Cobro, error) {
	ids := []string{}
	if ordenID != "" {
		ids = append(ids, ordenID)
	}
	if clave != "" {
		if v := tx.Bucket(cubetaClaves).Get([]byte(clave)); v != nil && string(v) != ordenID {
			ids = append(ids, string(v))
		}
	}
	r := []Cobro{}
	for _, id := range ids {
		v := tx.Bucket(cubetaCobros).Get([]byte(id))
		if v == nil {
			continue
		}
		var c Cobro
		if err := json.Unmarshal(v, &c); err != nil {
			return nil, fmt.Errorf("leer el cobro de %s: %w", id, err)
		}
		r = append(r, c)
	}
	return r, nil
}

// IntentarCobro hace, en una sola transacción de escritura, la revisión y el intento de cobro de una orden:
//
//   - si ya hay un cobro, lo devuelve sin cobrar otra vez;
//   - si la orden ya está en la DLQ o agotó maxIntentos, no intenta;
//   - si no, llama a cobrar con el número de intento y registra el cobro (publicado = false) o la falla.
//
// Si el proceso cae a mitad, la transacción no se confirma: ni el cobro ni el intento quedan registrados
func (l *Ledger) IntentarCobro(ctx context.Context, o eventos.OrdenCreada, huella string, origen Origen,
	maxIntentos int, cobrar CobrarFunc) (Intento, error) {
	var r Intento
	err := l.db.Update(func(tx *bolt.Tx) error {
		s, err := consultar(tx, o.IdempotencyKey, o.OrdenID)
		if err != nil {
			return err
		}
		if !s.Coincide(o.IdempotencyKey, o.OrdenID, huella) {
			return ErrConflicto
		}
		if s.Fallos != nil {
			r.Intentos, r.UltimoError = s.Fallos.Intentos, s.Fallos.UltimoError
		}
		switch {
		case s.Cobro != nil:
			r.Cobro = s.Cobro
			return nil
		case s.Fallos != nil && s.Fallos.EnDLQ:
			r.EnDLQ = true
			return nil
		case r.Intentos >= maxIntentos:
			r.Agotado = true
			return nil
		}

		resultado, err := cobrar(ctx, r.Intentos+1)
		if err != nil {
			return err // se deshace: el intento no ocurrió
		}
		ahora := eventos.FechaISO(l.reloj())

		if resultado.Falla != nil {
			f := Fallos{IdempotencyKey: o.IdempotencyKey, OrdenID: o.OrdenID, Huella: huella,
				Intentos: r.Intentos + 1, UltimoError: resultado.Falla.Error(), Fecha: ahora}
			if err := poner(tx, cubetaFallos, o.IdempotencyKey, f); err != nil {
				return err
			}
			r.Falla, r.Intentos, r.UltimoError = resultado.Falla, f.Intentos, f.UltimoError
			return nil
		}

		c := Cobro{
			OrdenID:        o.OrdenID,
			IdempotencyKey: o.IdempotencyKey,
			Huella:         huella,
			PagoID:         eventos.NuevoPagoID(),
			Estado:         resultado.Estado,
			Motivo:         resultado.Motivo,
			Monto:          o.Monto,
			Moneda:         o.Moneda,
			Fecha:          ahora,
			Intento:        r.Intentos + 1,
			Origen:         origen,
		}
		if err := poner(tx, cubetaCobros, c.OrdenID, c); err != nil {
			return err
		}
		if err := tx.Bucket(cubetaClaves).Put([]byte(c.IdempotencyKey), []byte(c.OrdenID)); err != nil {
			return err
		}
		r.Cobro, r.Nuevo = &c, true
		return nil
	})
	if err != nil {
		return Intento{}, err
	}
	return r, nil
}

// MarcarPublicado registra que Kafka confirmó el PagoProcesado de la orden
func (l *Ledger) MarcarPublicado(_ context.Context, ordenID string) error {
	return l.db.Update(func(tx *bolt.Tx) error {
		v := tx.Bucket(cubetaCobros).Get([]byte(ordenID))
		if v == nil {
			return fmt.Errorf("no hay cobro registrado para la orden %s", ordenID)
		}
		var c Cobro
		if err := json.Unmarshal(v, &c); err != nil {
			return err
		}
		if c.Publicado {
			return nil
		}
		fecha := eventos.FechaISO(l.reloj())
		c.Publicado, c.FechaPublicado = true, &fecha
		return poner(tx, cubetaCobros, ordenID, c)
	})
}

// MarcarEnDLQ registra que Kafka confirmó el envío de la orden a la DLQ por fallas del cobro
func (l *Ledger) MarcarEnDLQ(_ context.Context, clave string) error {
	return l.db.Update(func(tx *bolt.Tx) error {
		v := tx.Bucket(cubetaFallos).Get([]byte(clave))
		if v == nil {
			return fmt.Errorf("no hay fallos registrados para la clave %s", clave)
		}
		var f Fallos
		if err := json.Unmarshal(v, &f); err != nil {
			return err
		}
		f.EnDLQ, f.Fecha = true, eventos.FechaISO(l.reloj())
		return poner(tx, cubetaFallos, clave, f)
	})
}

func claveFailpoint(clave, punto string) []byte { return []byte(clave + "\x00" + punto) }

// FailpointDisparado dice si el failpoint ya se activó para la clave; cada uno se activa una sola vez,
// aunque el pod se reinicie con la misma configuración
func (l *Ledger) FailpointDisparado(_ context.Context, clave, punto string) (bool, error) {
	var disparado bool
	err := l.db.View(func(tx *bolt.Tx) error {
		disparado = tx.Bucket(cubetaFailpoints).Get(claveFailpoint(clave, punto)) != nil
		return nil
	})
	return disparado, err
}

// RegistrarFailpoint guarda que el failpoint se activó, antes de detener el procesamiento
func (l *Ledger) RegistrarFailpoint(_ context.Context, clave, punto string) error {
	return l.db.Update(func(tx *bolt.Tx) error {
		return tx.Bucket(cubetaFailpoints).Put(claveFailpoint(clave, punto), []byte(eventos.FechaISO(l.reloj())))
	})
}

// FailpointActivado es un failpoint ya activado
type FailpointActivado struct {
	Punto string `json:"punto"`
	Fecha string `json:"fecha"`
}

// Failpoints lista los failpoints activados para la clave
func (l *Ledger) Failpoints(_ context.Context, clave string) ([]FailpointActivado, error) {
	r := []FailpointActivado{}
	prefijo := []byte(clave + "\x00")
	err := l.db.View(func(tx *bolt.Tx) error {
		cur := tx.Bucket(cubetaFailpoints).Cursor()
		for k, v := cur.Seek(prefijo); k != nil && len(k) >= len(prefijo) && string(k[:len(prefijo)]) == string(prefijo); k, v = cur.Next() {
			r = append(r, FailpointActivado{Punto: string(k[len(prefijo):]), Fecha: string(v)})
		}
		return nil
	})
	return r, err
}

// ContarCobros cuenta los cobros registrados para la clave o el ordenId. Es el número que revisa la prueba
// de duplicados: tiene que ser 1
func (l *Ledger) ContarCobros(_ context.Context, clave, ordenID string) (int, error) {
	var n int
	err := l.db.View(func(tx *bolt.Tx) error {
		cobros, err := cobrosDe(tx, clave, ordenID)
		n = len(cobros)
		return err
	})
	return n, err
}

// Resumen cuenta lo que hay en el registro
type Resumen struct {
	Cobros       int `json:"cobros"`
	Aprobados    int `json:"aprobados"`
	Rechazados   int `json:"rechazados"`
	SinPublicar  int `json:"sinPublicar"`
	Reintentando int `json:"reintentando"`
	EnDLQ        int `json:"enDLQ"`
}

// Resumir cuenta cobros por estado, cobros sin publicar y órdenes con fallas
func (l *Ledger) Resumir(_ context.Context) (Resumen, error) {
	var r Resumen
	err := l.db.View(func(tx *bolt.Tx) error {
		err := tx.Bucket(cubetaCobros).ForEach(func(_, v []byte) error {
			var c Cobro
			if err := json.Unmarshal(v, &c); err != nil {
				return err
			}
			r.Cobros++
			if c.Estado == eventos.PagoAprobado {
				r.Aprobados++
			} else {
				r.Rechazados++
			}
			if !c.Publicado {
				r.SinPublicar++
			}
			return nil
		})
		if err != nil {
			return err
		}
		claves := tx.Bucket(cubetaClaves)
		return tx.Bucket(cubetaFallos).ForEach(func(k, v []byte) error {
			var f Fallos
			if err := json.Unmarshal(v, &f); err != nil {
				return err
			}
			switch {
			case f.EnDLQ:
				r.EnDLQ++
			case claves.Get(k) == nil:
				r.Reintentando++ // fallas sin cobro todavía
			}
			return nil
		})
	})
	return r, err
}

// Listar devuelve los últimos cobros registrados, del más reciente al más antiguo
func (l *Ledger) Listar(_ context.Context, limite int) ([]Cobro, error) {
	r := []Cobro{}
	err := l.db.View(func(tx *bolt.Tx) error {
		return tx.Bucket(cubetaCobros).ForEach(func(_, v []byte) error {
			var c Cobro
			if err := json.Unmarshal(v, &c); err != nil {
				return err
			}
			r = append(r, c)
			return nil
		})
	})
	sort.Slice(r, func(i, j int) bool { return r[i].Fecha > r[j].Fecha })
	if len(r) > limite {
		r = r[:limite]
	}
	return r, err
}

func poner(tx *bolt.Tx, cubeta []byte, clave string, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return tx.Bucket(cubeta).Put([]byte(clave), b)
}
