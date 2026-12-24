package ticketera.ordenes.aplicacion;

/** PublicacionFallidaException indica que Kafka no confirmó la orden; el motivo decide el código gRPC */
public class PublicacionFallidaException extends RuntimeException {

    /** Motivo distingue un fallo que se puede reintentar de un esquema que falta en el Registry */
    public enum Motivo {
        /** SIN_CONFIRMACION es un error o un plazo vencido de Kafka; se responde UNAVAILABLE */
        SIN_CONFIRMACION,
        /** ESQUEMA_NO_REGISTRADO es un subject sin la versión de OrdenCreada; se responde FAILED_PRECONDITION */
        ESQUEMA_NO_REGISTRADO
    }

    private final Motivo motivo;

    /** PublicacionFallidaException recibe el motivo, el mensaje y la causa */
    public PublicacionFallidaException(Motivo motivo, String mensaje, Throwable causa) {
        super(mensaje, causa);
        this.motivo = motivo;
    }

    /** motivo devuelve por qué no se publicó */
    public Motivo motivo() {
        return motivo;
    }
}
