package ticketera.ordenes.grpc;

import org.springframework.core.annotation.Order;
import org.springframework.grpc.server.GlobalServerInterceptor;
import org.springframework.grpc.server.exception.GrpcExceptionHandlerInterceptor;

import io.grpc.Context;
import io.grpc.Contexts;
import io.grpc.Metadata;
import io.grpc.ServerCall;
import io.grpc.ServerCallHandler;
import io.grpc.ServerInterceptor;

/** InterceptorDeComprador toma x-comprador-id de la metadata y lo deja en el contexto de la llamada */
@GlobalServerInterceptor
@Order(InterceptorDeComprador.ORDEN)
public class InterceptorDeComprador implements ServerInterceptor {

    /** ORDEN lo ubica por dentro de las trazas, las métricas y el registro */
    public static final int ORDEN = GrpcExceptionHandlerInterceptor.ORDER + 10;

    /** CABECERA es la metadata del comprador, la misma que lee Inventario */
    public static final Metadata.Key<String> CABECERA =
            Metadata.Key.of("x-comprador-id", Metadata.ASCII_STRING_MARSHALLER);

    /** COMPRADOR es la clave del contexto gRPC donde queda el comprador */
    private static final Context.Key<String> COMPRADOR = Context.key("ticketera.comprador");

    /** interceptCall publica el comprador para los callbacks de la llamada */
    @Override
    public <S, R> ServerCall.Listener<S> interceptCall(
            ServerCall<S, R> llamada, Metadata cabeceras, ServerCallHandler<S, R> siguiente) {
        String comprador = cabeceras.get(CABECERA);
        if (comprador == null || comprador.isBlank()) {
            return siguiente.startCall(llamada, cabeceras);
        }
        return Contexts.interceptCall(Context.current().withValue(COMPRADOR, comprador.strip()), llamada, cabeceras,
                siguiente);
    }

    /** actual devuelve el comprador de la llamada en curso o el valor por defecto */
    public static String actual(String porDefecto) {
        String comprador = COMPRADOR.get();
        return comprador == null ? porDefecto : comprador;
    }
}
