package ticketera.ordenes.inventario;

import io.grpc.ManagedChannel;
import io.grpc.ManagedChannelBuilder;
import io.opentelemetry.api.OpenTelemetry;
import io.opentelemetry.instrumentation.grpc.v1_6.GrpcTelemetry;

/** CanalDeInventario arma el canal hacia Inventario con la instrumentación de cliente de OpenTelemetry */
public final class CanalDeInventario {

    /** CanalDeInventario es privado porque la clase solo tiene métodos estáticos */
    private CanalDeInventario() {
    }

    /** instrumentado agrega el interceptor que abre el span CLIENT y escribe el traceparent en la metadata */
    public static ManagedChannel instrumentado(ManagedChannelBuilder<?> constructor, OpenTelemetry openTelemetry) {
        return constructor
                .intercept(GrpcTelemetry.builder(openTelemetry)
                        .setEmitMessageEvents(false)
                        .build()
                        .createClientInterceptor())
                .build();
    }
}
