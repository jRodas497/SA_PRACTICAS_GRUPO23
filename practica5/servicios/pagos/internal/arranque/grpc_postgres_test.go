package arranque

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	healthpb "google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/status"

	pb "ticketera/pagos/gen/ticketerav1"
	"ticketera/pagos/internal/servidor"
)

// Esta prueba levanta el servicio completo en un puerto real, con PostgreSQL real, y lo llama por gRPC como lo haría el
// orquestador. Usa la base de PAGOS_BD_PRUEBA, que en el agente de Jenkins es el contenedor postgres del pod.
// Kafka queda cerrado a propósito: el contrato dice que Pagos cobra igual y que los eventos esperan en la Outbox.
func TestElServicioAtiendePorGRPCConPostgres(t *testing.T) {
	url := os.Getenv("PAGOS_BD_PRUEBA")
	if testing.Short() || url == "" {
		t.Skip("prueba de integración gRPC: necesita PAGOS_BD_PRUEBA y se omite con -short")
	}
	base := baseVacia(t, url)
	r := levantar(t, configuracionDe(t, map[string]string{
		"POSTGRES_HOST": base.Host, "POSTGRES_PUERTO": strconv.Itoa(int(base.Port)), "POSTGRES_BASE": base.Database,
		"POSTGRES_USUARIO": base.User, "POSTGRES_CONTRASENA": contrasenaDe(base),
	}))
	pagos := pb.NewPagosServiceClient(r.conexion)

	t.Run("la readiness pasa a SERVING cuando la base está migrada", func(t *testing.T) {
		esperar(t, "readiness", 20*time.Second, func() bool {
			return r.salud(t, servidor.ServicioDePagos) == healthpb.HealthCheckResponse_SERVING
		})
	})

	orden := uuid.NewString()
	peticion := &pb.CobrarOrdenRequest{OrdenId: orden, ReservaId: uuid.NewString(),
		Monto: &pb.Dinero{Moneda: "GTQ", Centavos: 35_050}}
	var pagoID string

	t.Run("cobrar dos veces la misma orden devuelve un solo pago", func(t *testing.T) {
		primera, err := pagos.CobrarOrden(plazo(t), peticion)
		if err != nil {
			t.Fatal(err)
		}
		if !primera.Creado || primera.Pago.Estado != pb.EstadoPago_ESTADO_PAGO_APROBADO {
			t.Fatalf("primer cobro: %v", primera)
		}
		segunda, err := pagos.CobrarOrden(plazo(t), peticion)
		if err != nil {
			t.Fatal(err)
		}
		if segunda.Creado || segunda.Pago.PagoId != primera.Pago.PagoId {
			t.Fatalf("la orden se cobró otra vez: %v", segunda)
		}
		pagoID = primera.Pago.PagoId
	})

	t.Run("consultar devuelve el pago guardado", func(t *testing.T) {
		respuesta, err := pagos.ConsultarPago(plazo(t), &pb.ConsultarPagoRequest{OrdenId: orden})
		if err != nil {
			t.Fatal(err)
		}
		if respuesta.Pago.PagoId != pagoID || respuesta.Pago.Monto.Centavos != 35_050 {
			t.Fatalf("pago consultado: %v", respuesta.Pago)
		}
	})

	t.Run("revertir compensa el pago", func(t *testing.T) {
		respuesta, err := pagos.RevertirPago(plazo(t), &pb.RevertirPagoRequest{OrdenId: orden})
		if err != nil {
			t.Fatal(err)
		}
		if respuesta.Resultado != pb.ResultadoReversion_RESULTADO_REVERSION_REVERTIDO ||
			respuesta.Pago.Estado != pb.EstadoPago_ESTADO_PAGO_REVERTIDO {
			t.Fatalf("reversión: %v", respuesta)
		}
	})

	t.Run("una orden sin pago es NOT_FOUND", func(t *testing.T) {
		_, err := pagos.ConsultarPago(plazo(t), &pb.ConsultarPagoRequest{OrdenId: uuid.NewString()})
		if status.Code(err) != codes.NotFound {
			t.Fatalf("código %s; se esperaba NotFound", status.Code(err))
		}
	})
}

// plazo es el contexto de una llamada, con un límite para que una falla no cuelgue el pipeline.
func plazo(t *testing.T) context.Context {
	t.Helper()
	ctx, cancelar := context.WithTimeout(t.Context(), 10*time.Second)
	t.Cleanup(cancelar)
	return ctx
}

// contrasenaDe da un valor aunque la URL no traiga contraseña: Pagos exige la variable y el PostgreSQL del pod no la pide.
func contrasenaDe(c *pgx.ConnConfig) string {
	if c.Password != "" {
		return c.Password
	}
	return "sin-contrasena"
}

// baseVacia crea una base solo para esta prueba y la borra al terminar.
func baseVacia(t *testing.T, url string) *pgx.ConnConfig {
	t.Helper()
	config, err := pgx.ParseConfig(url)
	if err != nil {
		t.Fatal("PAGOS_BD_PRUEBA no es una URL de PostgreSQL válida")
	}
	sufijo := make([]byte, 6)
	_, _ = rand.Read(sufijo)
	nombre := "prueba_grpc_" + hex.EncodeToString(sufijo)
	ejecutar := func(sql string) error {
		ctx, cancelar := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancelar()
		admin, err := pgx.ConnectConfig(ctx, config)
		if err != nil {
			return err
		}
		defer admin.Close(ctx)
		_, err = admin.Exec(ctx, sql)
		return err
	}
	if err := ejecutar("CREATE DATABASE " + nombre); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := ejecutar("DROP DATABASE IF EXISTS " + nombre + " WITH (FORCE)"); err != nil && !strings.Contains(err.Error(), "does not exist") {
			t.Logf("no se pudo borrar %s: %v", nombre, err)
		}
	})
	base := config.Copy()
	base.Database = nombre
	return base
}
