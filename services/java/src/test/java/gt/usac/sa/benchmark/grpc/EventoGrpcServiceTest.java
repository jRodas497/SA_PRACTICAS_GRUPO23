package gt.usac.sa.benchmark.grpc;

import java.util.ArrayList;
import java.util.List;

import gt.usac.sa.benchmark.data.EventosMemoria;
import gt.usac.sa.ticketera.v1.Evento;
import gt.usac.sa.ticketera.v1.ListarEventosRequest;
import gt.usac.sa.ticketera.v1.ListarEventosResponse;
import gt.usac.sa.ticketera.v1.ObtenerEventoRequest;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.stub.StreamObserver;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

/** Casos 1-7 de docs/contrato.md llamando al servicio sin red. */
class EventoGrpcServiceTest {
    private static EventoGrpcService servicio;

    @BeforeAll
    static void cargar() throws Exception {
        servicio = new EventoGrpcService(new EventosMemoria("../../data/eventos.json"));
    }

    @Test
    void obtieneElPrimeroYElUltimoConTodosSusCampos() {
        Evento primero = obtener("EVT-0001").unico();
        assertEquals("EVT-0001", primero.getId());
        assertFalse(primero.getNombre().isEmpty());
        assertFalse(primero.getDescripcion().isEmpty());
        assertEquals("2027-03-26T19:00:00Z", primero.getFecha());
        assertFalse(primero.getUbicacion().isEmpty());
        assertEquals("EVT-1000", obtener("EVT-1000").unico().getId());
    }

    @Test
    void idVacioEsInvalidArgument() {
        assertEquals(Status.Code.INVALID_ARGUMENT, obtener("").codigoDeError());
    }

    @Test
    void idInexistenteOConOtraCapitalizacionEsNotFound() {
        assertEquals(Status.Code.NOT_FOUND, obtener("NO-EXISTE").codigoDeError());
        assertEquals(Status.Code.NOT_FOUND, obtener("evt-0001").codigoDeError());
        assertEquals(Status.Code.NOT_FOUND, obtener("EVT-1001").codigoDeError());
        assertEquals(Status.Code.NOT_FOUND, obtener(" EVT-0001").codigoDeError());
    }

    @Test
    void listaLosPrimeros50EnElOrdenDelDataset() {
        var observador = new Observador<ListarEventosResponse>();
        servicio.listarEventos(ListarEventosRequest.getDefaultInstance(), observador);
        List<Evento> eventos = observador.unico().getEventosList();
        assertEquals(50, eventos.size());
        for (int i = 0; i < 50; i++) assertEquals("EVT-%04d".formatted(i + 1), eventos.get(i).getId());
    }

    private static Observador<Evento> obtener(String id) {
        var observador = new Observador<Evento>();
        servicio.obtenerEvento(ObtenerEventoRequest.newBuilder().setId(id).build(), observador);
        return observador;
    }

    /** Guarda lo que el servicio envía y comprueba que la llamada termine una sola vez. */
    private static final class Observador<T> implements StreamObserver<T> {
        private final List<T> valores = new ArrayList<>();
        private Throwable error;
        private boolean completado;

        @Override public void onNext(T valor) { valores.add(valor); }
        @Override public void onError(Throwable t) { error = t; }
        @Override public void onCompleted() { completado = true; }

        T unico() {
            assertNull(error, "no se esperaba error");
            assertTrue(completado, "la llamada debe completarse");
            assertEquals(1, valores.size());
            return valores.getFirst();
        }

        Status.Code codigoDeError() {
            assertTrue(valores.isEmpty(), "no debe enviar respuesta con error");
            assertFalse(completado, "una llamada con error no se completa");
            var excepcion = assertInstanceOf(StatusRuntimeException.class, error);
            return excepcion.getStatus().getCode();
        }
    }
}
