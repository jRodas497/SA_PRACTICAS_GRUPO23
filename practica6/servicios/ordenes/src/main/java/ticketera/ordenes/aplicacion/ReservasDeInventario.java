package ticketera.ordenes.aplicacion;

import java.time.Instant;

/** ReservasDeInventario es el puerto de salida hacia ReservarAsiento de Inventario */
public interface ReservasDeInventario {

    /** reservar pide el asiento con requestId como clave idempotente o lanza ReservaFallidaException */
    Reserva reservar(String eventoId, String asientoId, String requestId, String compradorId);

    /** Reserva es la reserva concedida y su vencimiento */
    record Reserva(String reservaId, Instant venceEn) {
    }
}
