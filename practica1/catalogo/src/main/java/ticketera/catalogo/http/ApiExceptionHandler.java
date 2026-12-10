package ticketera.catalogo.http;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.dao.QueryTimeoutException;
import org.springframework.dao.TransientDataAccessException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import ticketera.catalogo.application.EventoNoEncontradoException;
import ticketera.catalogo.application.PlazoAgotadoException;

/** Contrato de errores HTTP sin SQL, secretos ni stack traces. */
@RestControllerAdvice(assignableTypes = EventoController.class)
public class ApiExceptionHandler {
    private static final Logger LOG = LoggerFactory.getLogger(ApiExceptionHandler.class);
    public record ErrorBody(String codigo, String mensaje) {}

    @ExceptionHandler({IllegalArgumentException.class, HttpMessageNotReadableException.class})
    public ResponseEntity<ErrorBody> invalido(Exception error) {
        return respuesta(HttpStatus.BAD_REQUEST, "INVALID_ARGUMENT", "Datos de entrada invalidos");
    }

    @ExceptionHandler(EventoNoEncontradoException.class)
    public ResponseEntity<ErrorBody> inexistente() {
        return respuesta(HttpStatus.NOT_FOUND, "NOT_FOUND", "Evento inexistente");
    }

    @ExceptionHandler({PlazoAgotadoException.class, QueryTimeoutException.class})
    public ResponseEntity<ErrorBody> plazoAgotado(Exception error) {
        LOG.warn("transporte=HTTP codigo=504 tipo={}", error.getClass().getSimpleName());
        return respuesta(HttpStatus.GATEWAY_TIMEOUT, "DEADLINE_EXCEEDED", "Plazo de la peticion agotado");
    }

    @ExceptionHandler({TransientDataAccessException.class, DataAccessResourceFailureException.class})
    public ResponseEntity<ErrorBody> noDisponible(Exception error) {
        LOG.warn("transporte=HTTP codigo=503 tipo={}", error.getClass().getSimpleName());
        return respuesta(HttpStatus.SERVICE_UNAVAILABLE, "UNAVAILABLE", "Almacenamiento no disponible");
    }

    @ExceptionHandler(DataAccessException.class)
    public ResponseEntity<ErrorBody> almacenamiento(Exception error) {
        return interno(error);
    }

    @ExceptionHandler(RuntimeException.class)
    public ResponseEntity<ErrorBody> interno(Exception error) {
        LOG.error("transporte=HTTP codigo=500 tipo={}", error.getClass().getSimpleName());
        return respuesta(HttpStatus.INTERNAL_SERVER_ERROR, "INTERNAL", "Error interno");
    }

    private ResponseEntity<ErrorBody> respuesta(HttpStatus status, String codigo, String mensaje) {
        return ResponseEntity.status(status).body(new ErrorBody(codigo, mensaje));
    }
}
