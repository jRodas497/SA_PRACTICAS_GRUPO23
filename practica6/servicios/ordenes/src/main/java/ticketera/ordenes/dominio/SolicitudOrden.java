package ticketera.ordenes.dominio;

/** SolicitudOrden son los datos de CrearOrden traducidos desde gRPC; metodoPago es null cuando no viene */
public record SolicitudOrden(
        String eventoId, String asiento, long monto, String moneda, String idempotencyKey, String metodoPago) {
}
