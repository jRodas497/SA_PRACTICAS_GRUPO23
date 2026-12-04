package ticketera.catalogo.application;

import java.time.Instant;
import java.util.Optional;
import java.util.UUID;

import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import ticketera.catalogo.domain.EstadoEvento;
import ticketera.catalogo.domain.Evento;
import ticketera.catalogo.persistence.EventoRepository;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

class CatalogoServiceTest {
    private final EventoRepository repository = mock(EventoRepository.class);
    private final CatalogoService service = new CatalogoService(repository);

    @Test
    void datosInvalidosNuncaLleganALaPersistencia() {
        var fecha = Instant.parse("2026-12-05T00:00:00Z");
        assertThrows(IllegalArgumentException.class, () -> service.crear(" ", "", fecha, "Guatemala"));
        assertThrows(IllegalArgumentException.class, () -> service.crear("Evento", "", fecha, null));
        assertThrows(IllegalArgumentException.class, () -> service.crear("Evento", "", null, "Guatemala"));
        assertThrows(IllegalArgumentException.class, () -> service.crear("Evento", "",
                Instant.parse("+10000-01-01T00:00:00Z"), "Guatemala"));
        assertThrows(IllegalArgumentException.class, () -> service.obtener("1-1-1-1-1"));
        assertThrows(IllegalArgumentException.class, () -> service.cancelar(null));
        verifyNoInteractions(repository);
    }

    @Test
    void creaActivoConUuidYDescripcionOpcionalSinUsarProtobuf() {
        when(repository.crear(any())).thenAnswer(llamada -> llamada.getArgument(0));
        var fecha = Instant.parse("2026-12-05T00:00:00Z");
        var creado = service.crear("Evento", null, fecha, "Guatemala");
        var captura = ArgumentCaptor.forClass(Evento.class);
        verify(repository).crear(captura.capture());
        assertEquals(creado, captura.getValue());
        assertNotNull(creado.id());
        assertEquals(EstadoEvento.ACTIVO, creado.estado());
        assertEquals("", creado.descripcion());
        assertEquals(fecha, creado.fecha());
    }

    @Test
    void ausenciaUsaExcepcionDeAplicacionIndependienteDelTransporte() {
        var id = UUID.randomUUID();
        when(repository.obtener(id)).thenReturn(Optional.empty());
        when(repository.cancelar(id)).thenReturn(Optional.empty());
        assertThrows(EventoNoEncontradoException.class, () -> service.obtener(id.toString()));
        assertThrows(EventoNoEncontradoException.class, () -> service.cancelar(id.toString()));
    }
}
