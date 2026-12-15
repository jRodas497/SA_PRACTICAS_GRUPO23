package ticketera.ordenes.dominio;

// Datos de CrearOrden ya traducidos desde gRPC; metodoPago es null cuando el cliente no lo envió
public record SolicitudOrden(
        String eventoId, String asiento, long monto, String moneda, String idempotencyKey, String metodoPago) {
}
