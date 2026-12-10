// healthprobe: sonda externa de grpc.health.v1.Health/Check (las imagenes distroless no traen shell ni curl).
// Sale con 0 solo si el estado es SERVING; imprime el estado en stdout.
//   healthprobe -addr eventos:50051 [-service ""] [-timeout 1s]
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	healthpb "google.golang.org/grpc/health/grpc_health_v1"
)

func main() {
	addr := flag.String("addr", "eventos:50051", "host:puerto")
	svc := flag.String("service", "", "nombre del servicio de salud (vacio = servidor completo)")
	timeout := flag.Duration("timeout", time.Second, "timeout total de la sonda")
	flag.Parse()

	ctx, cancel := context.WithTimeout(context.Background(), *timeout)
	defer cancel()
	conn, err := grpc.NewClient(*addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		fmt.Println("ERROR", err)
		os.Exit(2)
	}
	defer conn.Close()
	resp, err := healthpb.NewHealthClient(conn).Check(ctx, &healthpb.HealthCheckRequest{Service: *svc}, grpc.WaitForReady(true))
	if err != nil {
		fmt.Println("ERROR", err)
		os.Exit(2)
	}
	fmt.Println(resp.Status.String())
	if resp.Status != healthpb.HealthCheckResponse_SERVING {
		os.Exit(1)
	}
}
