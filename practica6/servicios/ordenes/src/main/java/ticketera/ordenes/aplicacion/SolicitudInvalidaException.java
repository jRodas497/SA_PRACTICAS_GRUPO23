package ticketera.ordenes.aplicacion;

import java.util.List;

/** SolicitudInvalidaException indica una solicitud que no cumple las reglas; se responde INVALID_ARGUMENT */
public class SolicitudInvalidaException extends RuntimeException {

    private final List<String> errores;

    /** SolicitudInvalidaException une los errores con "; " en el mensaje */
    public SolicitudInvalidaException(List<String> errores) {
        super(String.join("; ", errores));
        this.errores = List.copyOf(errores);
    }

    /** errores devuelve cada regla incumplida */
    public List<String> errores() {
        return errores;
    }
}
