package ticketera.catalogo.domain;

import java.time.Instant;
import java.util.UUID;

/** Datos persistentes del evento, independientes de Protobuf y JDBC. */
public record Evento(UUID id, String nombre, String descripcion, Instant fecha,
                     String ubicacion, EstadoEvento estado) {
}
