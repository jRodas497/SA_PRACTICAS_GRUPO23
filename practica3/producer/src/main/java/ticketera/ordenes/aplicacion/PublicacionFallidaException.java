package ticketera.ordenes.aplicacion;

// La publicación no se confirmó; el motivo decide el código gRPC que recibe el cliente
public class PublicacionFallidaException extends RuntimeException {

    public enum Motivo {
        // Kafka no confirmó a tiempo o respondió con error: el evento pudo quedar escrito o no (UNAVAILABLE)
        SIN_CONFIRMACION,
        // El esquema de OrdenCreada no está registrado en el Registry; reintentar no sirve (FAILED_PRECONDITION)
        ESQUEMA_NO_REGISTRADO
    }

    private final Motivo motivo;

    public PublicacionFallidaException(Motivo motivo, String mensaje, Throwable causa) {
        super(mensaje, causa);
        this.motivo = motivo;
    }

    public Motivo motivo() {
        return motivo;
    }
}
