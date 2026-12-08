package gt.usac.sa.benchmark;

import gt.usac.sa.ticketera.v1.EventoServiceGrpc;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;

class ContratoCompartidoTest {
    @Test
    void generaLosDosRpcConSusNombresCompletos() {
        assertEquals("ticketera.v1.EventoService/ObtenerEvento",
                EventoServiceGrpc.getObtenerEventoMethod().getFullMethodName());
        assertEquals("ticketera.v1.EventoService/ListarEventos",
                EventoServiceGrpc.getListarEventosMethod().getFullMethodName());
    }
}
