package ticketera.ordenes.aplicacion;

import java.util.List;

// La solicitud no cumple docs/contratos.md; el mensaje une los errores con "; " para INVALID_ARGUMENT
public class SolicitudInvalidaException extends RuntimeException {

    private final List<String> errores;

    public SolicitudInvalidaException(List<String> errores) {
        super(String.join("; ", errores));
        this.errores = List.copyOf(errores);
    }

    public List<String> errores() {
        return errores;
    }
}
