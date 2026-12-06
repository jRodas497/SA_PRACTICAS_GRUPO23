package gt.usac.sa.benchmark.data;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import static org.junit.jupiter.api.Assertions.*;

class EventosMemoriaTest {
    @TempDir Path temporal;

    @Test
    void leeDatasetCompartidoYConservaOrdenYBusquedaExacta() throws Exception {
        var datos = new EventosMemoria("../../data/eventos.json");
        var primeros = datos.primeros50();
        assertEquals(50, primeros.size());
        for (int i = 0; i < 50; i++) assertEquals("EVT-%04d".formatted(i + 1), primeros.get(i).id());
        assertEquals("EVT-1000", datos.obtener("EVT-1000").orElseThrow().id());
        assertTrue(datos.obtener("evt-0001").isEmpty());
        assertTrue(datos.obtener(" EVT-0001").isEmpty());
        assertThrows(UnsupportedOperationException.class, () -> primeros.clear());
    }

    @Test
    void rechazaArchivoInexistenteYJsonInvalido() throws Exception {
        assertThrows(Exception.class, () -> new EventosMemoria(temporal.resolve("no-existe.json").toString()));
        assertThrows(Exception.class, () -> cargar("{texto inválido"));
        assertThrows(IllegalArgumentException.class, () -> cargar("{}"));
        assertThrows(IllegalArgumentException.class, () -> cargar("[]"));
    }

    @Test
    void rechazaIdsDuplicadosCamposAusentesYFechasInvalidas() throws Exception {
        var eventos = ejemplos();
        eventos.set(1, eventos.get(0));
        String casoDuplicado = arreglo(eventos);
        assertThrows(IllegalArgumentException.class, () -> cargar(casoDuplicado));
        eventos = ejemplos();
        eventos.set(0, eventos.get(0).replace("\"id\":\"ID-0\"", "\"id\":\"\""));
        String casoIdVacio = arreglo(eventos);
        assertThrows(IllegalArgumentException.class, () -> cargar(casoIdVacio));
        eventos = ejemplos();
        eventos.set(0, eventos.get(0).replace(",\"ubicacion\":\"GT\"", ""));
        String casoCampoAusente = arreglo(eventos);
        assertThrows(IllegalArgumentException.class, () -> cargar(casoCampoAusente));
        eventos = ejemplos();
        eventos.set(0, eventos.get(0).replace("2027-01-01T00:00:00Z", "2027-02-30T00:00:00Z"));
        var conFechaInvalida = arreglo(eventos);
        assertThrows(IllegalArgumentException.class, () -> cargar(conFechaInvalida));
    }

    private EventosMemoria cargar(String contenido) throws Exception {
        Path archivo = temporal.resolve("eventos.json");
        Files.writeString(archivo, contenido);
        return new EventosMemoria(archivo.toString());
    }

    private static ArrayList<String> ejemplos() {
        var datos = new ArrayList<String>();
        for (int i = 0; i < 50; i++) datos.add("""
                {"id":"ID-%d","nombre":"Evento","descripcion":"","fecha":"2027-01-01T00:00:00Z","ubicacion":"GT"}
                """.formatted(i).trim());
        return datos;
    }

    private static String arreglo(ArrayList<String> eventos) {
        return "[" + String.join(",", eventos) + "]";
    }
}
