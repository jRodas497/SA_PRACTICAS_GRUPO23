package ticketera.catalogo.persistence;

import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Optional;
import java.util.UUID;

import org.springframework.jdbc.core.RowMapper;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Repository;
import org.springframework.transaction.annotation.Transactional;

import ticketera.catalogo.domain.EstadoEvento;
import ticketera.catalogo.domain.Evento;

@Repository
public class EventoRepository {
    private static final String COLUMNAS = "id, nombre, descripcion, fecha, ubicacion, estado";
    private static final RowMapper<Evento> MAPPER = EventoRepository::mapear;
    private final JdbcClient jdbc;

    public EventoRepository(JdbcClient jdbc) {
        this.jdbc = jdbc;
    }

    public List<Evento> listar() {
        // Incluye cancelados; el ID desempata fechas iguales de forma estable.
        return jdbc.sql("SELECT " + COLUMNAS + " FROM eventos ORDER BY fecha, id")
                .query(MAPPER).list();
    }

    public Optional<Evento> obtener(UUID id) {
        return jdbc.sql("SELECT " + COLUMNAS + " FROM eventos WHERE id = :id")
                .param("id", id).query(MAPPER).optional();
    }

    @Transactional
    public Evento crear(Evento evento) {
        return jdbc.sql("""
                INSERT INTO eventos (id, nombre, descripcion, fecha, ubicacion, estado)
                VALUES (:id, :nombre, :descripcion, :fecha, :ubicacion, :estado)
                RETURNING
                """ + COLUMNAS)
                .param("id", evento.id())
                .param("nombre", evento.nombre())
                .param("descripcion", evento.descripcion())
                .param("fecha", evento.fecha().atOffset(ZoneOffset.UTC))
                .param("ubicacion", evento.ubicacion())
                .param("estado", evento.estado().name())
                .query(MAPPER).single();
    }

    @Transactional
    public Optional<Evento> cancelar(UUID id) {
        // Una sola sentencia evita separar la lectura de la actualización.
        // Repetirla devuelve el mismo estado sin borrar el evento.
        return jdbc.sql("UPDATE eventos SET estado = 'CANCELADO' WHERE id = :id RETURNING " + COLUMNAS)
                .param("id", id).query(MAPPER).optional();
    }

    private static Evento mapear(ResultSet fila, int numero) throws SQLException {
        return new Evento(fila.getObject("id", UUID.class), fila.getString("nombre"),
                fila.getString("descripcion"), fila.getObject("fecha", OffsetDateTime.class).toInstant(),
                fila.getString("ubicacion"), EstadoEvento.valueOf(fila.getString("estado")));
    }
}
