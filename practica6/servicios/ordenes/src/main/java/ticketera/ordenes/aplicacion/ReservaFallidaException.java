package ticketera.ordenes.aplicacion;

import io.grpc.Metadata;
import io.grpc.Status;

/** ReservaFallidaException lleva el estado y los trailers con que respondió Inventario, para devolverlos tal cual */
public class ReservaFallidaException extends RuntimeException {

    private final transient Status estado;
    private final transient Metadata finales;

    /** ReservaFallidaException recibe el estado gRPC de Inventario y sus trailers, que pueden ser null */
    public ReservaFallidaException(Status estado, Metadata finales, Throwable causa) {
        super("Inventario no reservó el asiento: " + estado.getCode() + " " + estado.getDescription(), causa);
        this.estado = estado;
        this.finales = finales == null ? new Metadata() : finales;
    }

    /** estado devuelve el código y la descripción de Inventario */
    public Status estado() {
        return estado;
    }

    /** finales devuelve los trailers de Inventario, con el detalle ErrorInfo si lo hubo */
    public Metadata finales() {
        return finales;
    }
}
