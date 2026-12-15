package ticketera.ordenes.duplicados;

import java.time.Clock;
import java.time.ZoneOffset;

import ticketera.ordenes.aplicacion.CrearOrden;
import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.PublicadorOrdenes;
import ticketera.ordenes.aplicacion.PublicadorOrdenes.Publicacion;
import ticketera.ordenes.dominio.OrdenCreada;
import ticketera.ordenes.dominio.SolicitudOrden;

// Publica N veces el mismo OrdenCreada con el caso de uso CrearOrden, sin pasar por gRPC. El reloj se congela
// al inicio: ordenId (sale de la clave), fecha y demás campos son idénticos en todos los envíos. Cada envío
// espera su confirmación; en el primer fallo se detiene y lo informa, nunca lo cuenta como confirmado
public final class PublicacionRepetida {

    // Orden de prueba: valores fáciles de reconocer en el tópico y en el ledger del consumidor
    static final String EVENTO_ID = "EVT-PRUEBA-DUPLICADOS";
    static final String ASIENTO = "DUP-F01-01";
    static final long MONTO = 35000;
    static final String MONEDA = "GTQ";
    static final String METODO_PAGO_V2 = "TARJETA";

    private PublicacionRepetida() {
    }

    public static ResultadoDuplicados ejecutar(PublicadorOrdenes publicador, Clock reloj, OpcionesDuplicados o) {
        CrearOrden crearOrden = new CrearOrden(publicador, Clock.fixed(reloj.instant(), ZoneOffset.UTC));
        SolicitudOrden solicitud = new SolicitudOrden(EVENTO_ID, ASIENTO, MONTO, MONEDA, o.idempotencyKey(),
                o.version() == 2 ? METODO_PAGO_V2 : null);
        String ordenId = OrdenCreada.ordenIdPara(o.idempotencyKey());

        Integer particion = null;
        Long offsetInicial = null;
        Long offsetFinal = null;
        int confirmados = 0;
        for (int enviados = 1; enviados <= o.veces(); enviados++) {
            try {
                Publicacion p = crearOrden.ejecutar(solicitud).publicacion();
                confirmados++;
                if (particion == null) {
                    particion = p.particion();
                    offsetInicial = p.offset();
                }
                offsetFinal = p.offset();
            } catch (PublicacionFallidaException e) {
                return new ResultadoDuplicados(ordenId, o.idempotencyKey(), enviados, confirmados, particion,
                        offsetInicial, offsetFinal, e.motivo() + ": " + e.getMessage());
            }
        }
        return new ResultadoDuplicados(ordenId, o.idempotencyKey(), o.veces(), confirmados, particion,
                offsetInicial, offsetFinal, null);
    }
}
