package ticketera.ordenes.observabilidad;

import org.springframework.core.annotation.Order;
import org.springframework.grpc.server.GlobalServerInterceptor;

import io.grpc.Metadata;
import io.grpc.ServerCall;
import io.grpc.ServerCallHandler;
import io.grpc.ServerInterceptor;
import io.opentelemetry.api.OpenTelemetry;
import io.opentelemetry.instrumentation.grpc.v1_6.GrpcTelemetry;

/**
 * InterceptorDeTrazas abre el span SERVER de cada llamada con la instrumentación gRPC de OpenTelemetry y lo deja activo
 * mientras corre el servicio. Si la llamada trae traceparent continúa esa traza; si no, Órdenes empieza la compra
 */
@GlobalServerInterceptor
@Order(InterceptorDeTrazas.ORDEN)
public class InterceptorDeTrazas implements ServerInterceptor {

    /** ORDEN lo ubica por fuera de las métricas, para que el span cubra también los rechazos */
    public static final int ORDEN = InterceptorDeMetricas.ORDEN - 1;

    private final ServerInterceptor instrumentacion;

    /** InterceptorDeTrazas crea la instrumentación de servidor sin eventos por mensaje */
    public InterceptorDeTrazas(OpenTelemetry openTelemetry) {
        this.instrumentacion = GrpcTelemetry.builder(openTelemetry)
                .setEmitMessageEvents(false)
                .build()
                .createServerInterceptor();
    }

    /** interceptCall deja pasar sin span las llamadas de infraestructura y traza las demás */
    @Override
    public <S, R> ServerCall.Listener<S> interceptCall(
            ServerCall<S, R> llamada, Metadata cabeceras, ServerCallHandler<S, R> siguiente) {
        if (esDeInfraestructura(llamada.getMethodDescriptor().getServiceName())) {
            return siguiente.startCall(llamada, cabeceras);
        }
        return instrumentacion.interceptCall(llamada, cabeceras, siguiente);
    }

    /** esDeInfraestructura reconoce la salud estándar de gRPC y la reflexión */
    static boolean esDeInfraestructura(String servicio) {
        return servicio != null && (servicio.equals("grpc.health.v1.Health") || servicio.startsWith("grpc.reflection."));
    }
}
