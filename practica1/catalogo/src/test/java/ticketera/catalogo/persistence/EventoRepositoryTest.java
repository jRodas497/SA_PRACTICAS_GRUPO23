package ticketera.catalogo.persistence;

import java.time.Instant;
import java.util.UUID;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.transaction.annotation.Transactional;

import ticketera.catalogo.domain.EstadoEvento;
import ticketera.catalogo.domain.Evento;

import static org.junit.jupiter.api.Assertions.*;

/** Requiere una base exclusiva de pruebas: Flyway crea su esquema. */
@SpringBootTest(properties = "spring.grpc.server.port=0")
@Transactional
@EnabledIfEnvironmentVariable(named = "CATALOGO_DB_TEST", matches = "true")
class EventoRepositoryTest {
    @Autowired
    EventoRepository repository;

    private Evento nuevo(String nombre, Instant fecha) {
        return new Evento(UUID.randomUUID(), nombre, "", fecha, "Guatemala", EstadoEvento.ACTIVO);
    }

    @Test
    void creaYRecuperaTextoLiteralYFechaUTC() {
        var evento = nuevo("Concierto '); DROP TABLE eventos; --", Instant.parse("2026-12-05T00:30:00Z"));
        assertEquals(evento, repository.crear(evento));
        assertEquals(evento, repository.obtener(evento.id()).orElseThrow());
        assertEquals(1, repository.listar().size());
    }

    @Test
    void listaVaciaEIncluyeCanceladosEnOrdenCronologico() {
        assertTrue(repository.listar().isEmpty());
        var posterior = repository.crear(nuevo("Posterior", Instant.parse("2026-12-06T00:00:00Z")));
        var anterior = repository.crear(nuevo("Anterior", Instant.parse("2026-12-04T00:00:00Z")));
        repository.cancelar(anterior.id());
        var eventos = repository.listar();
        assertEquals(2, eventos.size());
        assertEquals(anterior.id(), eventos.get(0).id());
        assertEquals(EstadoEvento.CANCELADO, eventos.get(0).estado());
        assertEquals(posterior, eventos.get(1));
    }

    @Test
    void cancelarEsIdempotenteYConservaLosDatos() {
        var original = repository.crear(nuevo("Evento", Instant.parse("2026-12-04T18:00:00Z")));
        var esperado = new Evento(original.id(), original.nombre(), original.descripcion(),
                original.fecha(), original.ubicacion(), EstadoEvento.CANCELADO);
        assertEquals(esperado, repository.cancelar(original.id()).orElseThrow());
        assertEquals(esperado, repository.cancelar(original.id()).orElseThrow());
        assertEquals(esperado, repository.obtener(original.id()).orElseThrow());
        assertEquals(1, repository.listar().size());
    }

    @Test
    void idInexistenteNoProduceEventoNiCancelacion() {
        var id = UUID.randomUUID();
        assertTrue(repository.obtener(id).isEmpty());
        assertTrue(repository.cancelar(id).isEmpty());
        assertTrue(repository.listar().isEmpty());
    }
}
