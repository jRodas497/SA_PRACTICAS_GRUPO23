package ticketera.ordenes;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;

import org.apache.kafka.clients.producer.MockProducer;
import org.apache.kafka.common.KafkaException;
import org.apache.kafka.common.serialization.StringSerializer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

import com.google.rpc.ErrorInfo;

import io.grpc.ManagedChannel;
import io.grpc.Metadata;
import io.grpc.Server;
import io.grpc.ServerInterceptors;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.inprocess.InProcessChannelBuilder;
import io.grpc.inprocess.InProcessServerBuilder;
import io.grpc.protobuf.StatusProto;
import io.grpc.stub.MetadataUtils;
import io.micrometer.prometheusmetrics.PrometheusConfig;
import io.micrometer.prometheusmetrics.PrometheusMeterRegistry;
import io.opentelemetry.api.trace.SpanKind;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.sdk.trace.data.EventData;
import io.opentelemetry.sdk.trace.data.SpanData;
import ticketera.ordenes.aplicacion.CrearOrden;
import ticketera.ordenes.fallas.FallasControladas;
import ticketera.ordenes.fallas.PropiedadesDeFallas;
import ticketera.ordenes.grpc.InterceptorDeComprador;
import ticketera.ordenes.grpc.OrdenesGrpcService;
import ticketera.ordenes.inventario.CanalDeInventario;
import ticketera.ordenes.inventario.ReservasEnInventario;
import ticketera.ordenes.kafka.PublicadorKafka;
import ticketera.ordenes.observabilidad.ConfiguracionDeTrazas;
import ticketera.ordenes.observabilidad.ContadorDeOrdenes;
import ticketera.ordenes.observabilidad.CrearOrdenInstrumentado;
import ticketera.ordenes.observabilidad.InterceptorDeMetricas;
import ticketera.ordenes.observabilidad.InterceptorDeRegistro;
import ticketera.ordenes.observabilidad.InterceptorDeTrazas;
import ticketera.ordenes.prueba.InventarioFalso;
import ticketera.ordenes.prueba.RegistryEnMemoria;
import ticketera.ordenes.prueba.TrazasDePrueba;
import ticketera.v1.CrearOrdenRequest;
import ticketera.v1.CrearOrdenResponse;
import ticketera.v1.OrdenesServiceGrpc;
import ticketera.v1.OrdenesServiceGrpc.OrdenesServiceBlockingStub;

/**
 * CompraEnProcesoTest arma Órdenes completo en memoria: servidor gRPC con sus interceptores, Inventario falso por
 * gRPC, MockProducer con el serializador Avro real y un SDK de OpenTelemetry con exportador en memoria
 */
class CompraEnProcesoTest {

    /** EVENTO es un evento_id de servicios/inventario/fixtures/asientos.csv */
    private static final String EVENTO = "28034012-fc1d-45dd-b034-1b324758f0dc";

    /** ASIENTO es un asiento_id de ese evento */
    private static final String ASIENTO = "b681796d-f802-6bbd-6bd6-e80c50db6ed7";

    /** TOPICO es el tópico del contrato */
    private static final String TOPICO = "ordenes.creadas";

    /** COMPRADOR es la metadata que manda el cliente */
    private static final Metadata.Key<String> COMPRADOR = InterceptorDeComprador.CABECERA;

    private final TrazasDePrueba trazas = new TrazasDePrueba();
    private final RegistryEnMemoria registry = new RegistryEnMemoria();
    private final MockProducer<String, Object> productor =
            new MockProducer<>(true, null, new StringSerializer(), registry.cable());
    private final PrometheusMeterRegistry metricas = new PrometheusMeterRegistry(PrometheusConfig.DEFAULT);
    private final ContadorDeOrdenes creadas = new ContadorDeOrdenes(metricas.getPrometheusRegistry(), "ordenes");
    private final InventarioFalso inventario = new InventarioFalso();
    private final List<Duration> esperas = new CopyOnWriteArrayList<>();
    private final List<AutoCloseable> recursos = new CopyOnWriteArrayList<>();

    /** cerrar apaga servidores y canales de la prueba */
    @AfterEach
    void cerrar() throws Exception {
        for (AutoCloseable recurso : recursos.reversed()) {
            recurso.close();
        }
        registry.close();
        trazas.close();
    }

    /** Opciones son los parámetros que cambian entre pruebas */
    private record Opciones(Duration plazo, PropiedadesDeFallas fallas, double azar, boolean inventarioCaido) {

        /** normales son las del despliegue: plazo de 5 s y sin fallas */
        static Opciones normales() {
            return new Opciones(Duration.ofSeconds(5), PropiedadesDeFallas.sinFallas(), 0.5, false);
        }
    }

    /** levantar arranca Inventario falso y Órdenes y devuelve un cliente de Órdenes */
    private OrdenesServiceBlockingStub levantar(Opciones opciones) throws Exception {
        registry.registrar(1);
        String nombreInventario = "inventario-" + UUID.randomUUID();
        if (!opciones.inventarioCaido()) {
            Server servidorInventario = InProcessServerBuilder.forName(nombreInventario)
                    .addService(inventario.definicion()).build().start();
            recursos.add(() -> servidorInventario.shutdownNow().awaitTermination(5, TimeUnit.SECONDS));
        }
        ManagedChannel canalInventario = CanalDeInventario.instrumentado(
                InProcessChannelBuilder.forName(nombreInventario), trazas.sdk());
        recursos.add(() -> canalInventario.shutdownNow().awaitTermination(5, TimeUnit.SECONDS));

        Tracer tracer = trazas.sdk().getTracer(ConfiguracionDeTrazas.INSTRUMENTACION);
        PublicadorKafka publicador = new PublicadorKafka(productor, TOPICO, 1, Duration.ofSeconds(5), tracer,
                trazas.sdk().getPropagators().getTextMapPropagator());
        FallasControladas fallas = new FallasControladas(opciones.fallas(), opciones::azar, esperas::add);
        CrearOrdenInstrumentado caso = new CrearOrdenInstrumentado(
                new CrearOrden(new ReservasEnInventario(canalInventario, opciones.plazo()), publicador,
                        Clock.systemUTC()),
                tracer, fallas, creadas);

        String nombreOrdenes = "ordenes-" + UUID.randomUUID();
        Server servidorOrdenes = InProcessServerBuilder.forName(nombreOrdenes)
                .addService(ServerInterceptors.intercept(new OrdenesGrpcService(caso, "comprador-demo"),
                        new InterceptorDeComprador(), new InterceptorDeRegistro(), new InterceptorDeMetricas(metricas),
                        new InterceptorDeTrazas(trazas.sdk())))
                .build().start();
        recursos.add(() -> servidorOrdenes.shutdownNow().awaitTermination(5, TimeUnit.SECONDS));
        ManagedChannel canalOrdenes = InProcessChannelBuilder.forName(nombreOrdenes).build();
        recursos.add(() -> canalOrdenes.shutdownNow().awaitTermination(5, TimeUnit.SECONDS));

        Metadata cabeceras = new Metadata();
        cabeceras.put(COMPRADOR, "ana");
        return OrdenesServiceGrpc.newBlockingStub(canalOrdenes)
                .withInterceptors(MetadataUtils.newAttachHeadersInterceptor(cabeceras))
                .withDeadlineAfter(20, TimeUnit.SECONDS);
    }

    /** compra arma una solicitud válida con la clave indicada */
    private static CrearOrdenRequest compra(String clave) {
        return CrearOrdenRequest.newBuilder().setEventoId(EVENTO).setAsiento(ASIENTO).setMonto(35000)
                .setMoneda("GTQ").setIdempotencyKey(clave).build();
    }

    /** buscar devuelve el único span del tipo pedido */
    private static SpanData buscar(List<SpanData> spans, SpanKind tipo) {
        return spans.stream().filter(s -> s.getKind() == tipo).reduce((a, b) -> {
            throw new AssertionError("hay más de un span " + tipo + ": " + spans);
        }).orElseThrow(() -> new AssertionError("no hay span " + tipo + ": " + spans));
    }

    /** buscarManual devuelve el span ordenes.crear_orden */
    private static SpanData buscarManual(List<SpanData> spans) {
        return spans.stream().filter(s -> s.getName().equals(CrearOrdenInstrumentado.SPAN)).findFirst()
                .orElseThrow(() -> new AssertionError("no hay span manual: " + spans));
    }

    /** razon saca el reason del ErrorInfo de un error gRPC */
    private static String razon(StatusRuntimeException error) throws Exception {
        com.google.rpc.Status detalle = StatusProto.fromThrowable(error);
        assertThat(detalle).as("el error no trae grpc-status-details-bin").isNotNull();
        return detalle.getDetails(0).unpack(ErrorInfo.class).getReason();
    }

    /** codigoDe devuelve el código gRPC de lo que lanzó la llamada */
    private static Status.Code codigoDe(Throwable error) {
        return ((StatusRuntimeException) error).getStatus().getCode();
    }

    /** unaSolaTrazaConLosCuatroSpans comprueba la jerarquía SERVER, manual, CLIENT y PRODUCER */
    @Test
    void unaSolaTrazaConLosCuatroSpans() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(Opciones.normales());

        CrearOrdenResponse respuesta = cliente.crearOrden(compra("k6-traza-0001"));

        List<SpanData> spans = trazas.esperarTerminados(4);
        SpanData servidor = buscar(spans, SpanKind.SERVER);
        SpanData manual = buscarManual(spans);
        SpanData haciaInventario = buscar(spans, SpanKind.CLIENT);
        SpanData envio = buscar(spans, SpanKind.PRODUCER);
        assertThat(spans).hasSize(4).extracting(SpanData::getTraceId).containsOnly(servidor.getTraceId());
        assertThat(servidor.getName()).isEqualTo("ticketera.v1.OrdenesService/CrearOrden");
        assertThat(manual.getParentSpanId()).isEqualTo(servidor.getSpanId());
        assertThat(haciaInventario.getName()).isEqualTo("ticketera.v1.InventarioService/ReservarAsiento");
        assertThat(haciaInventario.getParentSpanId()).isEqualTo(manual.getSpanId());
        assertThat(envio.getParentSpanId()).isEqualTo(manual.getSpanId());
        assertThat(manual.getAttributes().asMap().toString())
                .contains("ticketera.orden_id=" + respuesta.getOrdenId())
                .contains("ticketera.reserva_id=" + respuesta.getReservaId());
    }

    /** elMismoTraceIdViajaEnLaMetadataYEnElHeaderDeKafka compara lo que recibió Inventario con lo que vio Pagos */
    @Test
    void elMismoTraceIdViajaEnLaMetadataYEnElHeaderDeKafka() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(Opciones.normales());

        cliente.crearOrden(compra("k6-traza-0002"));

        List<SpanData> spans = trazas.esperarTerminados(4);
        String enMetadata = inventario.llamadas.getFirst().traceparent();
        String enKafka = new String(productor.history().getFirst().headers().lastHeader("traceparent").value(),
                StandardCharsets.UTF_8);
        String traceId = buscar(spans, SpanKind.SERVER).getTraceId();
        assertThat(enMetadata).startsWith("00-" + traceId + "-" + buscar(spans, SpanKind.CLIENT).getSpanId() + "-");
        assertThat(enKafka).startsWith("00-" + traceId + "-" + buscar(spans, SpanKind.PRODUCER).getSpanId() + "-");
        assertThat(enMetadata.split("-")[1]).isEqualTo(enKafka.split("-")[1]);
    }

    /** flujoFelizReservaConLaClaveYPublicaElOrdenIdDelContrato revisa request_id, comprador y clave del registro */
    @Test
    void flujoFelizReservaConLaClaveYPublicaElOrdenIdDelContrato() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(Opciones.normales());

        CrearOrdenResponse respuesta = cliente.crearOrden(compra("k6-feliz-0001"));

        InventarioFalso.Llamada llamada = inventario.llamadas.getFirst();
        assertThat(llamada.peticion().getRequestId()).isEqualTo("k6-feliz-0001");
        assertThat(llamada.peticion().getEventoId()).isEqualTo(EVENTO);
        assertThat(llamada.peticion().getAsientoId()).isEqualTo(ASIENTO);
        assertThat(llamada.comprador()).isEqualTo("ana");
        assertThat(respuesta.getOrdenId())
                .isEqualTo(UUID.nameUUIDFromBytes("orden:k6-feliz-0001".getBytes(StandardCharsets.UTF_8)).toString());
        assertThat(respuesta.getReservaId()).isNotBlank();
        assertThat(respuesta.getTopico()).isEqualTo(TOPICO);
        assertThat(productor.history()).singleElement()
                .satisfies(r -> assertThat(r.key()).isEqualTo(respuesta.getOrdenId()));
    }

    /** asientoOcupadoDevuelveElEstadoDeInventarioYNoPublica conserva FAILED_PRECONDITION y su ErrorInfo */
    @Test
    void asientoOcupadoDevuelveElEstadoDeInventarioYNoPublica() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(Opciones.normales());
        inventario.ocupar(ASIENTO);

        assertThatThrownBy(() -> cliente.crearOrden(compra("k6-ocupado-0001")))
                .isInstanceOfSatisfying(StatusRuntimeException.class, e -> {
                    assertThat(e.getStatus().getCode()).isEqualTo(Status.Code.FAILED_PRECONDITION);
                    try {
                        assertThat(razon(e)).isEqualTo("ASIENTO_NO_DISPONIBLE");
                    } catch (Exception falla) {
                        throw new AssertionError(falla);
                    }
                });
        assertThat(productor.history()).isEmpty();
        assertThat(creadas.valor()).isZero();
    }

    /** falloDeKafkaRespondeErrorYElReintentoReutilizaLaReserva usa la misma clave dos veces */
    @Test
    void falloDeKafkaRespondeErrorYElReintentoReutilizaLaReserva() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(Opciones.normales());
        productor.sendException = new KafkaException("broker caído");

        assertThatThrownBy(() -> cliente.crearOrden(compra("k6-kafka-0001")))
                .satisfies(e -> assertThat(codigoDe(e)).isEqualTo(Status.Code.UNAVAILABLE));

        productor.sendException = null;
        CrearOrdenResponse respuesta = cliente.crearOrden(compra("k6-kafka-0001"));

        assertThat(inventario.llamadas).hasSize(2)
                .extracting(l -> l.peticion().getRequestId()).containsOnly("k6-kafka-0001");
        assertThat(respuesta.getReservaId()).isNotBlank();
        assertThat(respuesta.getOrdenId())
                .isEqualTo(UUID.nameUUIDFromBytes("orden:k6-kafka-0001".getBytes(StandardCharsets.UTF_8)).toString());
        assertThat(creadas.valor()).isEqualTo(1);
        assertThat(metricas.scrape()).contains("code=\"UNAVAILABLE\"");
    }

    /** reintentoTrasKafkaDevuelveLaMismaReserva compara el reserva_id con el que Inventario entregó al principio */
    @Test
    void reintentoTrasKafkaDevuelveLaMismaReserva() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(Opciones.normales());
        CrearOrdenResponse primera = cliente.crearOrden(compra("k6-kafka-0002"));
        productor.sendException = new KafkaException("broker caído");
        assertThatThrownBy(() -> cliente.crearOrden(compra("k6-kafka-0003"))).isInstanceOf(StatusRuntimeException.class);
        productor.sendException = null;

        CrearOrdenResponse repetida = cliente.crearOrden(compra("k6-kafka-0002"));

        assertThat(repetida.getReservaId()).isEqualTo(primera.getReservaId());
        assertThat(repetida.getOrdenId()).isEqualTo(primera.getOrdenId());
    }

    /** tasaDeErroresDevuelveInternalSinLlamarAInventario prueba FALLA_TASA_ERRORES=1 */
    @Test
    void tasaDeErroresDevuelveInternalSinLlamarAInventario() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(new Opciones(Duration.ofSeconds(5),
                new PropiedadesDeFallas(Duration.ZERO, 1), 0.99, false));

        assertThatThrownBy(() -> cliente.crearOrden(compra("k6-falla-0001")))
                .isInstanceOfSatisfying(StatusRuntimeException.class, e -> {
                    assertThat(e.getStatus().getCode()).isEqualTo(Status.Code.INTERNAL);
                    try {
                        assertThat(razon(e)).isEqualTo(FallasControladas.RAZON);
                    } catch (Exception falla) {
                        throw new AssertionError(falla);
                    }
                });

        assertThat(inventario.llamadas).isEmpty();
        assertThat(productor.history()).isEmpty();
        SpanData manual = buscarManual(trazas.esperarTerminados(2));
        assertThat(manual.getEvents()).extracting(EventData::getName).containsExactly("falla.error", "exception");
        assertThat(metricas.scrape()).contains("code=\"INTERNAL\"");
    }

    /** latenciaInyectadaSeVeComoLatenciaYNoComoError prueba FALLA_LATENCIA sin dormir de verdad */
    @Test
    void latenciaInyectadaSeVeComoLatenciaYNoComoError() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(new Opciones(Duration.ofSeconds(5),
                new PropiedadesDeFallas(Duration.ofMillis(800), 0), 0.5, false));

        CrearOrdenResponse respuesta = cliente.crearOrden(compra("k6-latencia-0001"));

        assertThat(respuesta.getOrdenId()).isNotBlank();
        assertThat(esperas).containsExactly(Duration.ofMillis(800));
        SpanData manual = buscarManual(trazas.esperarTerminados(4));
        assertThat(manual.getEvents()).singleElement().satisfies(evento -> {
            assertThat(evento.getName()).isEqualTo("falla.latencia");
            assertThat(evento.getAttributes().asMap().toString()).contains("ticketera.falla.latencia_ms=800");
        });
    }

    /** inventarioLentoDentroDelPlazoNoEsError deja que la demora se vea en la duración */
    @Test
    void inventarioLentoDentroDelPlazoNoEsError() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(Opciones.normales());
        inventario.demorar(Duration.ofMillis(300));

        long inicio = System.nanoTime();
        cliente.crearOrden(compra("k6-lento-0001"));

        assertThat(Duration.ofNanos(System.nanoTime() - inicio)).isGreaterThanOrEqualTo(Duration.ofMillis(300));
        assertThat(metricas.scrape()).contains("code=\"OK\"").doesNotContain("code=\"DEADLINE_EXCEEDED\"");
    }

    /** plazoHaciaInventarioVencidoEsDeadlineExceeded usa un plazo corto para comprobar que se respeta */
    @Test
    void plazoHaciaInventarioVencidoEsDeadlineExceeded() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(new Opciones(Duration.ofMillis(100),
                PropiedadesDeFallas.sinFallas(), 0.5, false));
        inventario.demorar(Duration.ofMillis(600));

        assertThatThrownBy(() -> cliente.crearOrden(compra("k6-plazo-0001")))
                .satisfies(e -> assertThat(codigoDe(e)).isEqualTo(Status.Code.DEADLINE_EXCEEDED));
        assertThat(productor.history()).isEmpty();
    }

    /** inventarioCaidoEsUnavailable no publica si no hay con quién reservar */
    @Test
    void inventarioCaidoEsUnavailable() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(new Opciones(Duration.ofSeconds(5),
                PropiedadesDeFallas.sinFallas(), 0.5, true));

        assertThatThrownBy(() -> cliente.crearOrden(compra("k6-caido-0001")))
                .satisfies(e -> assertThat(codigoDe(e)).isEqualTo(Status.Code.UNAVAILABLE));
        assertThat(productor.history()).isEmpty();
    }

    /** metricasConLosNombresYBucketsDelContrato revisa el texto que raspa Prometheus */
    @Test
    void metricasConLosNombresYBucketsDelContrato() throws Exception {
        OrdenesServiceBlockingStub cliente = levantar(Opciones.normales());
        cliente.crearOrden(compra("k6-metricas-0001"));
        inventario.ocupar("otro-asiento");
        assertThatThrownBy(() -> cliente.crearOrden(compra("k6-metricas-0002").toBuilder()
                .setAsiento("otro-asiento").build())).isInstanceOf(StatusRuntimeException.class);
        assertThatThrownBy(() -> cliente.crearOrden(compra("corta"))).isInstanceOf(StatusRuntimeException.class);

        String texto = metricas.scrape();

        assertThat(texto)
                .contains("ticketera_requests_total{code=\"OK\",method=\"CrearOrden\"} 1.0")
                .contains("ticketera_requests_total{code=\"FAILED_PRECONDITION\",method=\"CrearOrden\"} 1.0")
                .contains("ticketera_requests_total{code=\"INVALID_ARGUMENT\",method=\"CrearOrden\"} 1.0")
                .contains("ticketera_orders_created_total{service=\"ordenes\"} 1.0")
                .doesNotContain("ticketera_orders_total")
                .doesNotContain("ReservarAsiento");
        for (String limite : List.of("0.005", "0.01", "0.025", "0.05", "0.1", "0.25", "0.5", "1.0", "2.5", "5.0",
                "10.0", "+Inf")) {
            assertThat(texto).contains("ticketera_request_duration_seconds_bucket{code=\"OK\",method=\"CrearOrden\",le=\""
                    + limite + "\"}");
        }
        assertThat(texto.lines().filter(l -> l.startsWith("ticketera_request_duration_seconds_bucket{code=\"OK\"")))
                .hasSize(12);
    }
}
