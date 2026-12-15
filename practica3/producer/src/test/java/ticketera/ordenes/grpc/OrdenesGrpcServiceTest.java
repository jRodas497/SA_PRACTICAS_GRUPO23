package ticketera.ordenes.grpc;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowableOfType;

import java.io.IOException;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import io.grpc.ManagedChannel;
import io.grpc.Server;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.inprocess.InProcessChannelBuilder;
import io.grpc.inprocess.InProcessServerBuilder;
import ticketera.ordenes.aplicacion.CrearOrden;
import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.PublicacionFallidaException.Motivo;
import ticketera.ordenes.aplicacion.PublicadorFalso;
import ticketera.v1.CrearOrdenRequest;
import ticketera.v1.CrearOrdenResponse;
import ticketera.v1.EstadoOrden;
import ticketera.v1.OrdenesServiceGrpc;
import ticketera.v1.OrdenesServiceGrpc.OrdenesServiceBlockingStub;

// Llama a CrearOrden por un canal gRPC en memoria, como lo haría grpcurl, con el publicador falso detrás
class OrdenesGrpcServiceTest {

    private static final Clock RELOJ = Clock.fixed(Instant.parse("2026-12-13T18:00:00Z"), ZoneOffset.UTC);

    private final PublicadorFalso publicador = new PublicadorFalso();
    private Server servidor;
    private ManagedChannel canal;
    private OrdenesServiceBlockingStub cliente;

    @BeforeEach
    void iniciar() throws IOException {
        String nombre = InProcessServerBuilder.generateName();
        servidor = InProcessServerBuilder.forName(nombre).directExecutor()
                .addService(new OrdenesGrpcService(new CrearOrden(publicador, RELOJ))).build().start();
        canal = InProcessChannelBuilder.forName(nombre).directExecutor().build();
        cliente = OrdenesServiceGrpc.newBlockingStub(canal);
    }

    @AfterEach
    void detener() {
        canal.shutdownNow();
        servidor.shutdownNow();
    }

    private static CrearOrdenRequest.Builder valida() {
        return CrearOrdenRequest.newBuilder().setEventoId("EVT-ESTADIO-0001").setAsiento("NORTE-F05-12")
                .setMonto(35000).setMoneda("GTQ").setIdempotencyKey("idem-fixture-0001");
    }

    private Status.Code codigoDe(CrearOrdenRequest solicitud) {
        return catchThrowableOfType(StatusRuntimeException.class, () -> cliente.crearOrden(solicitud))
                .getStatus().getCode();
    }

    @Test
    void solicitudValidaRespondeConLaOrdenPendienteDePagoYDondeQuedoEscrita() {
        CrearOrdenResponse respuesta = cliente.crearOrden(valida().build());

        assertThat(respuesta.getOrdenId()).isEqualTo("32b724c4-6d8c-34c2-9956-92d58b8418ff");
        assertThat(respuesta.getEstado()).isEqualTo(EstadoOrden.ESTADO_ORDEN_PENDIENTE_PAGO);
        assertThat(respuesta.getFecha()).isEqualTo("2026-12-13T18:00:00.000Z");
        assertThat(respuesta.getTopico()).isEqualTo("ordenes.creadas");
        assertThat(respuesta.getParticion()).isEqualTo(1);
        assertThat(respuesta.getOffset()).isZero();
        assertThat(respuesta.getVersionEsquema()).isEqualTo(1);
    }

    // proto3 distingue "no vino" de "vino vacío" solo en campos optional; sin metodo_pago el evento lleva null
    @Test
    void metodoPagoLlegaAlEventoSoloSiElClienteLoEnvia() {
        cliente.crearOrden(valida().build());
        cliente.crearOrden(valida().setMetodoPago("TARJETA").build());

        assertThat(publicador.publicados).extracting("metodoPago").containsExactly(null, "TARJETA");
    }

    @Test
    void solicitudInvalidaDaInvalidArgumentConCadaCampoYNoPublica() {
        StatusRuntimeException error = catchThrowableOfType(StatusRuntimeException.class,
                () -> cliente.crearOrden(valida().setMonto(0).setMoneda("gtq").build()));

        assertThat(error.getStatus().getCode()).isEqualTo(Status.Code.INVALID_ARGUMENT);
        assertThat(error.getStatus().getDescription())
                .isEqualTo("monto: debe ser mayor que 0; moneda: debe tener 3 letras mayúsculas");
        assertThat(publicador.publicados).isEmpty();
    }

    @Test
    void sinConfirmacionDeKafkaDaUnavailable() {
        publicador.fallarCon(new PublicacionFallidaException(Motivo.SIN_CONFIRMACION, "tiempo agotado", null));

        StatusRuntimeException error = catchThrowableOfType(StatusRuntimeException.class,
                () -> cliente.crearOrden(valida().build()));

        assertThat(error.getStatus().getCode()).isEqualTo(Status.Code.UNAVAILABLE);
        assertThat(error.getStatus().getDescription()).contains("misma idempotency_key");
    }

    @Test
    void esquemaNoRegistradoDaFailedPrecondition() {
        publicador.fallarCon(new PublicacionFallidaException(Motivo.ESQUEMA_NO_REGISTRADO, "40401", null));

        assertThat(codigoDe(valida().build())).isEqualTo(Status.Code.FAILED_PRECONDITION);
    }

    // Un error no previsto no expone detalles internos al cliente
    @Test
    void errorInesperadoDaInternalSinDetalles() {
        publicador.fallarCon(new IllegalStateException("detalle interno"));

        StatusRuntimeException error = catchThrowableOfType(StatusRuntimeException.class,
                () -> cliente.crearOrden(valida().build()));

        assertThat(error.getStatus().getCode()).isEqualTo(Status.Code.INTERNAL);
        assertThat(error.getStatus().getDescription()).doesNotContain("detalle interno");
    }
}
