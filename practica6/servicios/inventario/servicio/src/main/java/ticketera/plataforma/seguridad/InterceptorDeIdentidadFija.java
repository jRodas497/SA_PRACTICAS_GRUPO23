package ticketera.plataforma.seguridad;

import io.grpc.Context;
import io.grpc.Contexts;
import io.grpc.Metadata;
import io.grpc.ServerCall;
import io.grpc.ServerCallHandler;
import io.grpc.ServerInterceptor;
import java.util.Set;
import org.springframework.core.annotation.Order;
import org.springframework.grpc.server.GlobalServerInterceptor;

/**
 * InterceptorDeIdentidadFija reemplaza a la seguridad cuando TICKETERA_SEGURIDAD_HABILITADA=false, en el clúster local
 * de la práctica 6, que no tiene Keycloak. Publica como principal al comprador de la metadata x-comprador-id, o a
 * comprador-demo si no viene, con el rol comprador. No valida nada: no se usa fuera de ese entorno.
 */
@GlobalServerInterceptor
@Order(InterceptorDeSeguridad.ORDEN)
public class InterceptorDeIdentidadFija implements ServerInterceptor {

    /** COMPRADOR_POR_DEFECTO es el sub que se usa cuando la llamada no trae x-comprador-id */
    public static final String COMPRADOR_POR_DEFECTO = "comprador-demo";

    /** CABECERA es la metadata con el comprador */
    static final Metadata.Key<String> CABECERA = Metadata.Key.of("x-comprador-id", Metadata.ASCII_STRING_MARSHALLER);

    /** interceptCall deja el principal en el contexto, igual que lo haría la seguridad con un token válido */
    @Override
    public <S, R> ServerCall.Listener<S> interceptCall(
            ServerCall<S, R> llamada, Metadata cabeceras, ServerCallHandler<S, R> siguiente) {
        String comprador = cabeceras.get(CABECERA);
        String sub = comprador == null || comprador.isBlank() ? COMPRADOR_POR_DEFECTO : comprador.strip();
        PrincipalAutenticado principal = new PrincipalAutenticado(sub, Set.of("comprador"));
        Context contexto = ContextoDeSeguridad.conPrincipal(Context.current(), principal);
        return Contexts.interceptCall(contexto, llamada, cabeceras, siguiente);
    }
}
