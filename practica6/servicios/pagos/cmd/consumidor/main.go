// consumidor arranca el consumidor de pagos: lee OrdenCreada de ordenes.creadas en el grupo pagos, cobra
// cada orden una sola vez y publica PagoProcesado en pagos.procesados. La configuración entra solo por
// variables de entorno (servicios/pagos/README.md).
//
// Códigos de salida: 0 al detenerse con SIGTERM o SIGINT, 1 si algo falla al arrancar o al correr, 2 si la
// configuración no es válida
package main

import (
	"context"
	"errors"
	"log/slog"
	"os"
	"os/signal"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/redis/go-redis/v9"
	"github.com/redis/go-redis/v9/maintnotifications"

	"ticketera/pagos/internal/codec"
	"ticketera/pagos/internal/config"
	"ticketera/pagos/internal/consumidor"
	"ticketera/pagos/internal/idempotencia"
	"ticketera/pagos/internal/ledger"
	"ticketera/pagos/internal/observabilidad"
	"ticketera/pagos/internal/pasarela"
	"ticketera/pagos/internal/procesador"
	"ticketera/pagos/internal/registro"
	"ticketera/pagos/internal/salud"
)

// servicio es el nombre de Pagos en las tres señales: service en logs y métricas, service.name en las trazas
const servicio = "pagos"

func main() {
	os.Exit(ejecutar())
}

func ejecutar() int {
	log := observabilidad.NuevoRegistro(os.Stdout, servicio)

	cfg, err := config.Cargar(os.Getenv)
	if err != nil {
		log.Error("no se puede arrancar", "error", err)
		return 2
	}
	ctx, detener := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer detener()

	// Trazas y métricas antes que nada, para que las demás piezas ya las encuentren listas
	metricas := observabilidad.NuevasMetricas(servicio)
	cerrarTrazas, err := observabilidad.IniciarTrazas(ctx, servicio, log, metricas.Exportacion)
	if err != nil {
		log.Error("no se puede arrancar", "error", err)
		return 1
	}
	defer func() {
		c, cancelar := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancelar()
		if err := cerrarTrazas(c); err != nil {
			log.Warn("quedaron spans sin enviar al Collector", "error", err)
		}
	}()

	// Lo que /estado muestra se va llenando a medida que arranca cada pieza; el servidor de salud lo lee
	// desde otra goroutine
	var (
		procListo atomic.Pointer[procesador.Procesador]
		kafListo  atomic.Pointer[consumidor.Kafka]
		fpsListo  atomic.Pointer[procesador.Failpoints]
	)
	srvSalud := salud.Nuevo(cfg.PuertoSalud, func() any {
		e := map[string]any{"grupo": cfg.Grupo, "ledger": cfg.RutaLedger, "failpoint": fpsListo.Load().Estado()}
		if p := procListo.Load(); p != nil {
			e["procesador"] = p.Metricas().Instantanea()
		}
		if k := kafListo.Load(); k != nil {
			e["kafka"] = k.Estado()
		}
		return e
	})
	srvSalud.Metricas(metricas.Handler())
	if err := srvSalud.Iniciar(log); err != nil {
		log.Error("no se puede arrancar", "error", err)
		return 1
	}
	defer func() {
		c, cancelar := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancelar()
		_ = srvSalud.Cerrar(c)
	}()

	// 1-2. Registro de cobros. Un solo proceso lo escribe: si otro lo tiene abierto, se espera
	led, err := ledger.Abrir(ctx, cfg.RutaLedger, 2*time.Second, func() {
		log.Warn("otro proceso tiene el registro de cobros; se espera a que lo suelte", "ledger", cfg.RutaLedger)
	})
	if err != nil {
		return salida(ctx, log, "abrir el registro de cobros", err)
	}
	defer led.Close()
	srvSalud.ConsultasCobros(led)

	// 3. Esquemas de schemas/ e ids de los esquemas de salida en el Registry
	esq, err := codec.CargarEsquemas(cfg.DirEsquemas)
	if err != nil {
		return salida(ctx, log, "cargar los esquemas", err)
	}
	cod := codec.Nuevo(registro.Nuevo(cfg.RegistryURL, 10*time.Second), esq, cfg.SubjectPagos(), cfg.SubjectDLQ())
	if err := reintentar(ctx, log, "buscar en el Registry los esquemas de PagoProcesado y OrdenDLQ", cod.Preparar); err != nil {
		return salida(ctx, log, "preparar el Registry", err)
	}

	// 4. Redis
	rdb := redis.NewClient(&redis.Options{
		Addr:                     cfg.RedisAddr,
		DialTimeout:              3 * time.Second,
		ReadTimeout:              3 * time.Second,
		WriteTimeout:             3 * time.Second,
		MaxRetries:               1,
		MaintNotificationsConfig: &maintnotifications.Config{Mode: maintnotifications.ModeDisabled},
	})
	defer rdb.Close()
	if err := reintentar(ctx, log, "conectar con Redis", func(ctx context.Context) error {
		return rdb.Ping(ctx).Err()
	}); err != nil {
		return salida(ctx, log, "conectar con Redis", err)
	}

	// 5. Kafka
	kaf, err := consumidor.Nuevo(consumidor.Opciones{
		Brokers: cfg.KafkaBrokers,
		Grupo:   cfg.Grupo,
		Topico:  cfg.TopicoOrdenes,
	}, log)
	if err != nil {
		return salida(ctx, log, "crear el cliente de Kafka", err)
	}
	defer kaf.Cerrar()
	kafListo.Store(kaf)

	// 6. Procesador
	propietario, _ := os.Hostname()
	fps := procesador.NuevosFailpoints(procesador.Punto(cfg.Failpoint), cfg.FailpointClave, led, log)
	fpsListo.Store(fps)
	proc := procesador.Nuevo(procesador.Dependencias{
		Codec:        cod,
		Idempotencia: idempotencia.NuevoRedis(rdb, cfg.Lease),
		Registro:     led,
		Publicador:   kaf,
		Confirmador:  kaf,
		Cobrador: pasarela.ConFallas{
			Cobrador: pasarela.Simulada{
				MontoMaximo:  cfg.CobroMontoMaximo,
				PrefijoFalla: cfg.CobroPrefijoFalla,
				Demora:       cfg.CobroDemora,
			},
			Latencia:    cfg.FallaLatencia,
			TasaErrores: cfg.FallaTasaErrores,
			Log:         log,
		},
		Failpoints: fps,
		Observador: metricas,
		Log:        log,
	}, procesador.Opciones{
		TopicoPagos:    cfg.TopicoPagos,
		TopicoDLQ:      cfg.TopicoDLQ,
		Grupo:          cfg.Grupo,
		PausaReintento: cfg.CobroPausaReintento,
		Propietario:    propietario,
	})
	procListo.Store(proc)

	srvSalud.MarcarListo()
	log.Info("consumidor de pagos listo",
		"brokers", cfg.KafkaBrokers, "grupo", cfg.Grupo, "topico", cfg.TopicoOrdenes,
		"topicoPagos", cfg.TopicoPagos, "topicoDLQ", cfg.TopicoDLQ, "ledger", cfg.RutaLedger,
		"lease", cfg.Lease.String(), "enableAutoCommit", false, "maxIntentosCobro", procesador.MaxIntentosCobro,
		"cobroPrefijoFalla", cfg.CobroPrefijoFalla, "cobroMontoMaximo", cfg.CobroMontoMaximo,
		"fallaLatencia", cfg.FallaLatencia.String(), "fallaTasaErrores", cfg.FallaTasaErrores,
		"failpoint", fps.Estado())

	if err := kaf.Ejecutar(ctx, proc); err != nil {
		log.Error("el consumidor se detuvo por un error", "error", err)
		return 1
	}
	log.Info("consumidor de pagos detenido; lo que no tuvo commit se reentrega al volver")
	return 0
}

// reintentar repite f con espera creciente hasta que funciona o se cancela ctx
func reintentar(ctx context.Context, log *slog.Logger, que string, f func(context.Context) error) error {
	espera := time.Second
	for intento := 1; ; intento++ {
		c, cancelar := context.WithTimeout(ctx, 10*time.Second)
		err := f(c)
		cancelar()
		if err == nil {
			return nil
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		log.Warn("no se pudo "+que+"; se reintenta", "intento", intento, "espera", espera.String(), "error", err)
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(espera):
		}
		espera = min(espera*2, 15*time.Second)
	}
}

// salida decide el código cuando el arranque no termina: 0 si se pidió detener, 1 si falló
func salida(ctx context.Context, log *slog.Logger, que string, err error) int {
	if ctx.Err() != nil && errors.Is(err, ctx.Err()) {
		log.Info("detenido durante el arranque", "paso", que)
		return 0
	}
	log.Error("no se puede arrancar", "paso", que, "error", err)
	return 1
}
