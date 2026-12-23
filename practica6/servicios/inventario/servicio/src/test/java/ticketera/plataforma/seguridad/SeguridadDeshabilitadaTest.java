package ticketera.plataforma.seguridad;

import static org.assertj.core.api.Assertions.assertThat;

import io.grpc.ClientInterceptors;
import io.grpc.ManagedChannel;
import io.grpc.Metadata;
import io.grpc.Server;
import io.grpc.inprocess.InProcessChannelBuilder;
import io.grpc.inprocess.InProcessServerBuilder;
import io.grpc.stub.MetadataUtils;
import io.grpc.stub.StreamObserver;
import java.io.IOException;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.boot.WebApplicationType;
import org.springframework.boot.autoconfigure.EnableAutoConfiguration;
import org.springframework.boot.builder.SpringApplicationBuilder;
import org.springframework.context.ConfigurableApplicationContext;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Import;
import org.springframework.grpc.server.service.GrpcServiceConfigurer;
import org.springframework.grpc.server.service.GrpcServiceDiscoverer;
import ticketera.v1.InventarioServiceGrpc;
import ticketera.v1.ReservarAsientoRequest;
import ticketera.v1.ReservarAsientoResponse;

/** SeguridadDeshabilitadaTest comprueba la identidad fija con ticketera.seguridad.habilitada=false */
class SeguridadDeshabilitadaTest {

    /** COMPRADORES anota el sub y los roles que ve el servicio en cada llamada */
    private static final List<String> COMPRADORES = new CopyOnWriteArrayList<>();

    private static ConfigurableApplicationContext contexto;

    private static Server servidor;

    private static ManagedChannel canal;

    /** Aplicacion ensambla la configuración real de seguridad y un servicio que anota el principal */
    @EnableAutoConfiguration
    @Import(ConfiguracionDeSeguridad.class)
    static class Aplicacion {

        /** inventario anota el principal de cada reserva y responde vacío */
        @Bean
        InventarioServiceGrpc.InventarioServiceImplBase inventario() {
            return new InventarioServiceGrpc.InventarioServiceImplBase() {
                /** reservarAsiento anota quién reserva */
                @Override
                public void reservarAsiento(ReservarAsientoRequest peticion,
                        StreamObserver<ReservarAsientoResponse> respuesta) {
                    COMPRADORES.add(ContextoDeSeguridad.principalActual()
                            .map(principal -> principal.sub() + principal.roles())
                            .orElse("sin principal"));
                    respuesta.onNext(ReservarAsientoResponse.getDefaultInstance());
                    respuesta.onCompleted();
                }
            };
        }
    }

    /** arrancar levanta la aplicación con la seguridad apagada y el servidor en proceso */
    @BeforeAll
    static void arrancar() throws IOException {
        contexto = new SpringApplicationBuilder(Aplicacion.class)
                .web(WebApplicationType.NONE)
                .run(
                        "--ticketera.seguridad.habilitada=false",
                        "--spring.grpc.server.factory.enabled=false",
                        "--spring.main.keep-alive=false",
                        "--spring.main.banner-mode=off",
                        "--spring.grpc.server.health.services.validate-membership=false",
                        "--spring.autoconfigure.exclude="
                                + "org.springframework.boot.jdbc.autoconfigure.DataSourceAutoConfiguration");

        GrpcServiceConfigurer configurador = contexto.getBean(GrpcServiceConfigurer.class);
        String nombre = InProcessServerBuilder.generateName();
        InProcessServerBuilder constructor = InProcessServerBuilder.forName(nombre).directExecutor();
        contexto.getBean(GrpcServiceDiscoverer.class).findServices()
                .forEach(servicio -> constructor.addService(configurador.configure(servicio, null)));
        servidor = constructor.build().start();
        canal = InProcessChannelBuilder.forName(nombre).directExecutor().build();
    }

    /** detener cierra el canal, el servidor y la aplicación */
    @AfterAll
    static void detener() {
        canal.shutdownNow();
        servidor.shutdownNow();
        contexto.close();
    }

    /** limpiar vacía las anotaciones antes de cada prueba */
    @BeforeEach
    void limpiar() {
        COMPRADORES.clear();
    }

    /** soloQuedaLaIdentidadFija verifica que no hay validador ni interceptor de tokens */
    @Test
    void soloQuedaLaIdentidadFija() {
        assertThat(contexto.getBeansOfType(ValidadorDeToken.class)).isEmpty();
        assertThat(contexto.getBeansOfType(InterceptorDeSeguridad.class)).isEmpty();
        assertThat(contexto.getBeansOfType(InterceptorDeIdentidadFija.class)).hasSize(1);
    }

    /** sinTokenNiCabeceraReservaCompradorDemo verifica el comprador por defecto con el rol comprador */
    @Test
    void sinTokenNiCabeceraReservaCompradorDemo() {
        InventarioServiceGrpc.newBlockingStub(canal).reservarAsiento(ReservarAsientoRequest.getDefaultInstance());

        assertThat(COMPRADORES).containsExactly("comprador-demo[comprador]");
    }

    /** laCabeceraEligeAlComprador verifica que x-comprador-id llega como sub */
    @Test
    void laCabeceraEligeAlComprador() {
        Metadata cabeceras = new Metadata();
        cabeceras.put(InterceptorDeIdentidadFija.CABECERA, "comprador-k6-7");

        InventarioServiceGrpc.newBlockingStub(ClientInterceptors.intercept(canal,
                MetadataUtils.newAttachHeadersInterceptor(cabeceras)))
                .reservarAsiento(ReservarAsientoRequest.getDefaultInstance());

        assertThat(COMPRADORES).containsExactly("comprador-k6-7[comprador]");
    }
}
