package ticketera.ordenes.observabilidad;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.slf4j.event.Level;
import org.springframework.core.annotation.Order;
import org.springframework.grpc.server.GlobalServerInterceptor;
import org.springframework.grpc.server.exception.GrpcExceptionHandlerInterceptor;

import io.grpc.ForwardingServerCall;
import io.grpc.Metadata;
import io.grpc.ServerCall;
import io.grpc.ServerCallHandler;
import io.grpc.ServerInterceptor;
import io.grpc.Status;

/** InterceptorDeRegistro escribe una línea por llamada con su código y duración, sin metadata ni mensajes */
@GlobalServerInterceptor
@Order(InterceptorDeRegistro.ORDEN)
public class InterceptorDeRegistro implements ServerInterceptor {

    /** ORDEN lo ubica por dentro de las trazas, para que la línea lleve el trace_id */
    public static final int ORDEN = GrpcExceptionHandlerInterceptor.ORDER + 5;

    /** LOG es el registro de las llamadas */
    private static final Logger LOG = LoggerFactory.getLogger(InterceptorDeRegistro.class);

    /** interceptCall anota el cierre de las llamadas de negocio */
    @Override
    public <S, R> ServerCall.Listener<S> interceptCall(
            ServerCall<S, R> llamada, Metadata cabeceras, ServerCallHandler<S, R> siguiente) {
        if (InterceptorDeTrazas.esDeInfraestructura(llamada.getMethodDescriptor().getServiceName())) {
            return siguiente.startCall(llamada, cabeceras);
        }
        String metodo = llamada.getMethodDescriptor().getFullMethodName();
        long inicio = System.nanoTime();
        return siguiente.startCall(new ForwardingServerCall.SimpleForwardingServerCall<>(llamada) {
            /** close registra el resultado antes de responder */
            @Override
            public void close(Status estado, Metadata finales) {
                registrar(metodo, estado.getCode(), inicio);
                super.close(estado, finales);
            }
        }, cabeceras);
    }

    /** registrar usa ERROR para las fallas del servidor e INFO para el resto */
    private static void registrar(String metodo, Status.Code codigo, long inicio) {
        Level nivel = switch (codigo) {
            case INTERNAL, UNKNOWN, UNAVAILABLE, DATA_LOSS, DEADLINE_EXCEEDED -> Level.ERROR;
            default -> Level.INFO;
        };
        LOG.atLevel(nivel)
                .addKeyValue("modulo", "ordenes")
                .addKeyValue("operacion", metodo)
                .addKeyValue("resultado", codigo.name())
                .addKeyValue("duracionMs", (System.nanoTime() - inicio) / 1_000_000)
                .log("Llamada gRPC terminada");
    }
}
