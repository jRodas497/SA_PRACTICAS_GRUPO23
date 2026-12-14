package ticketera.ordenes.dominio;

import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.UUID;

// Evento OrdenCreada tal como lo define schemas/OrdenCreada-v2.avsc; metodoPago es null si no viene.
// El productor no guarda estado: todo sale de la solicitud y de la hora en que se atiende
public record OrdenCreada(String ordenId, String eventoId, String asiento, long monto, String moneda,
        String idempotencyKey, String fecha, String metodoPago) {

    // ISO 8601 en UTC con milisegundos siempre presentes, por ejemplo 2026-12-13T18:00:00.000Z
    private static final DateTimeFormatter FECHA =
            DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC);

    // UUID versión 3 de "orden:" + clave: un reintento con la misma clave da el mismo ordenId y la misma partición
    public static String ordenIdPara(String idempotencyKey) {
        return UUID.nameUUIDFromBytes(("orden:" + idempotencyKey).getBytes(StandardCharsets.UTF_8)).toString();
    }

    // Arma el evento de una solicitud ya validada; la fecha es la de esta llamada, no la de la primera
    public static OrdenCreada desde(SolicitudOrden s, Instant ahora) {
        return new OrdenCreada(ordenIdPara(s.idempotencyKey()), s.eventoId(), s.asiento(), s.monto(), s.moneda(),
                s.idempotencyKey(), FECHA.format(ahora), s.metodoPago());
    }
}
