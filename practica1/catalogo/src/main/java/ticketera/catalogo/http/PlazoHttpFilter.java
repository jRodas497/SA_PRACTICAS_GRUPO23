package ticketera.catalogo.http;

import java.io.IOException;
import java.time.Duration;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;
import ticketera.catalogo.application.Plazo;

/**
 * Fija el plazo de cada petición antes de la seguridad. El cliente puede acortarlo
 * con X-Timeout-Ms, nunca ampliarlo por encima del máximo del servidor.
 */
@Component
@Order(Ordered.HIGHEST_PRECEDENCE)
@ConditionalOnProperty(name = "catalogo.http.enabled", havingValue = "true")
public class PlazoHttpFilter extends OncePerRequestFilter {
    private final long maximoMs;

    public PlazoHttpFilter(@Value("${catalogo.timeout.max-ms}") long maximoMs) {
        this.maximoMs = maximoMs;
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
            throws ServletException, IOException {
        Plazo.iniciar(Duration.ofMillis(Math.min(maximoMs, pedidoPorCliente(request))));
        try {
            chain.doFilter(request, response);
        } finally {
            Plazo.limpiar();
        }
    }

    private long pedidoPorCliente(HttpServletRequest request) {
        try {
            long ms = Long.parseLong(request.getHeader("X-Timeout-Ms"));
            return ms > 0 ? ms : maximoMs;
        } catch (NumberFormatException e) { // ausente o inválido: se usa el máximo
            return maximoMs;
        }
    }
}
