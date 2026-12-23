// emisor publica compras sintéticas en ordenes.creadas para probar Pagos, la propagación por Kafka, el
// Collector, Jaeger y el lag sin depender de Órdenes ni de Inventario.
//
// Cada compra es una traza propia con service.name emisor-sintetico: un span raíz y un span PRODUCER que
// viaja en el header traceparent. Escribe una línea JSON por compra con su trace_id. No reemplaza la prueba
// integrada: ahí la traza debe empezar en Órdenes y pasar por Inventario.
//
//	emisor -n 5 -monto 35000 -intervalo 200ms
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/hamba/avro/v2"
	"github.com/twmb/franz-go/pkg/kgo"
	"go.opentelemetry.io/otel"

	"ticketera/pagos/internal/codec"
	"ticketera/pagos/internal/consumidor"
	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/observabilidad"
	"ticketera/pagos/internal/registro"
)

func main() {
	n := flag.Int("n", 1, "compras a publicar")
	monto := flag.Int64("monto", 35000, "monto en centavos; más de 10000000 lo rechaza la pasarela simulada")
	prefijo := flag.String("prefijo", "sintetica-", "prefijo de la clave de idempotencia; falla-cobro-x- termina en la DLQ")
	intervalo := flag.Duration("intervalo", 0, "pausa entre compras")
	otlp := flag.String("otlp", "", "Collector del emisor; vacío usa OTEL_EXPORTER_OTLP_ENDPOINT")
	flag.Parse()
	if *otlp != "" {
		if err := os.Setenv("OTEL_EXPORTER_OTLP_ENDPOINT", *otlp); err != nil {
			fmt.Fprintln(os.Stderr, "emisor:", err)
			os.Exit(1)
		}
	}
	if err := emitir(*n, *monto, *prefijo, *intervalo); err != nil {
		fmt.Fprintln(os.Stderr, "emisor:", err)
		os.Exit(1)
	}
}

func variable(nombre, porDefecto string) string {
	if v := os.Getenv(nombre); v != "" {
		return v
	}
	return porDefecto
}

func emitir(n int, monto int64, prefijo string, intervalo time.Duration) (err error) {
	ctx, cancelar := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancelar()

	// Corre dentro del pod de Pagos y hereda su OTEL_SERVICE_NAME: sin esto, sus spans dirían que son de Pagos
	if err := os.Setenv("OTEL_SERVICE_NAME", "emisor-sintetico"); err != nil {
		return err
	}
	log := observabilidad.NuevoRegistro(os.Stderr, "emisor-sintetico")
	cerrar, err := observabilidad.IniciarTrazas(ctx, "emisor-sintetico", log, nil)
	if err != nil {
		return err
	}
	defer func() {
		if errCierre := cerrar(ctx); err == nil && errCierre != nil {
			err = fmt.Errorf("enviar los spans: %w", errCierre)
		}
	}()

	texto, err := os.ReadFile(filepath.Join(variable("ESQUEMAS_DIR", "/app/schemas"), codec.ArchivoLectorOrden))
	if err != nil {
		return err
	}
	esquema, err := codec.Parsear(string(texto))
	if err != nil {
		return err
	}
	topico := variable("TOPICO_ORDENES_CREADAS", "ordenes.creadas")
	id, err := registro.Nuevo(os.Getenv("SCHEMA_REGISTRY_URL"), 10*time.Second).
		IDDeEsquema(ctx, topico+"-value", string(texto))
	if err != nil {
		return fmt.Errorf("buscar el esquema de OrdenCreada: %w", err)
	}
	cliente, err := kgo.NewClient(kgo.SeedBrokers(strings.Split(os.Getenv("KAFKA_BOOTSTRAP_SERVERS"), ",")...),
		kgo.ClientID("emisor-sintetico"), kgo.RecordDeliveryTimeout(20*time.Second))
	if err != nil {
		return err
	}
	defer cliente.Close()

	salida := json.NewEncoder(os.Stdout)
	inicio := time.Now().UnixNano()
	for i := range n {
		if i > 0 {
			time.Sleep(intervalo)
		}
		clave := fmt.Sprintf("%s%d-%d", prefijo, inicio, i)
		orden := eventos.OrdenCreada{OrdenID: eventos.OrdenIDPara(clave), EventoID: "EVT-SINTETICO",
			Asiento: fmt.Sprintf("SIN-F01-%d", i), Monto: monto, Moneda: "GTQ", IdempotencyKey: clave,
			Fecha: eventos.FechaISO(time.Now())}
		cuerpo, err := avro.Marshal(esquema, orden)
		if err != nil {
			return err
		}
		traza, err := publicar(ctx, cliente, &kgo.Record{Topic: topico, Key: []byte(orden.OrdenID),
			Value: codec.Enmarcar(id, cuerpo)})
		if err != nil {
			return fmt.Errorf("publicar la compra %d: %w", i, err)
		}
		if err := salida.Encode(map[string]string{"trace_id": traza, "ordenId": orden.OrdenID, "idempotencyKey": clave}); err != nil {
			return err
		}
	}
	return nil
}

func publicar(ctx context.Context, cliente *kgo.Client, r *kgo.Record) (string, error) {
	ctx, raiz := otel.Tracer("ticketera/pagos/emisor").Start(ctx, "compra sintética")
	defer raiz.End()
	ctx, envio := consumidor.IniciarEnvio(ctx, r)
	err := cliente.ProduceSync(ctx, r).FirstErr()
	consumidor.Terminar(envio, err)
	return raiz.SpanContext().TraceID().String(), err
}
