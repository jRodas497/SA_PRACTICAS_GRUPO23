package ticketera.ordenes.dominio;

import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.UUID;

/** OrdenCreada es el evento de schemas/OrdenCreada-v2.avsc; metodoPago queda en null si no viene */
public record OrdenCreada(String ordenId, String eventoId, String asiento, long monto, String moneda,
        String idempotencyKey, String fecha, String metodoPago) {

    /** FECHA escribe ISO 8601 en UTC con milisegundos, por ejemplo 2026-12-13T18:00:00.000Z */
    private static final DateTimeFormatter FECHA =
            DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC);

    /** ordenIdPara calcula el UUID v3 de "orden:" + clave, así un reintento da el mismo ordenId */
    public static String ordenIdPara(String idempotencyKey) {
        return UUID.nameUUIDFromBytes(("orden:" + idempotencyKey).getBytes(StandardCharsets.UTF_8)).toString();
    }

    /** desde arma el evento de una solicitud ya validada con la hora de esta llamada */
    public static OrdenCreada desde(SolicitudOrden s, Instant ahora) {
        return new OrdenCreada(ordenIdPara(s.idempotencyKey()), s.eventoId(), s.asiento(), s.monto(), s.moneda(),
                s.idempotencyKey(), FECHA.format(ahora), s.metodoPago());
    }
}
