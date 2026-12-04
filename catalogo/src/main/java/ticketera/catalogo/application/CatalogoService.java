package ticketera.catalogo.application;

import java.time.Instant;
import java.util.List;
import java.util.UUID;

import org.springframework.stereotype.Service;
import ticketera.catalogo.domain.EstadoEvento;
import ticketera.catalogo.domain.Evento;
import ticketera.catalogo.persistence.EventoRepository;

/** Operaciones y validaciones comunes, sin dependencias de transporte. */
@Service
public class CatalogoService {
    private static final Instant FECHA_MINIMA = Instant.parse("0001-01-01T00:00:00Z");
    private static final Instant FECHA_MAXIMA = Instant.parse("9999-12-31T23:59:59.999999999Z");
    private final EventoRepository repository;

    public CatalogoService(EventoRepository repository) {
        this.repository = repository;
    }

    public List<Evento> listar() {
        return repository.listar();
    }

    public Evento obtener(String id) {
        return repository.obtener(uuid(id)).orElseThrow(EventoNoEncontradoException::new);
    }

    public Evento crear(String nombre, String descripcion, Instant fecha, String ubicacion) {
        if (nombre == null || nombre.isBlank() || ubicacion == null || ubicacion.isBlank()) {
            throw new IllegalArgumentException("Nombre y ubicacion son obligatorios");
        }
        if (fecha == null || fecha.isBefore(FECHA_MINIMA) || fecha.isAfter(FECHA_MAXIMA)) {
            throw new IllegalArgumentException("Fecha obligatoria entre los anios 0001 y 9999");
        }
        return repository.crear(new Evento(UUID.randomUUID(), nombre, descripcion == null ? "" : descripcion,
                fecha, ubicacion, EstadoEvento.ACTIVO));
    }

    public Evento cancelar(String id) {
        return repository.cancelar(uuid(id)).orElseThrow(EventoNoEncontradoException::new);
    }

    private static UUID uuid(String texto) {
        if (texto == null) throw new IllegalArgumentException("ID debe ser un UUID completo");
        try {
            var id = UUID.fromString(texto);
            if (!id.toString().equalsIgnoreCase(texto)) throw new IllegalArgumentException();
            return id;
        } catch (IllegalArgumentException e) {
            throw new IllegalArgumentException("ID debe ser un UUID completo");
        }
    }
}
