package ticketera.ordenes.aplicacion;

import java.time.Clock;
import java.util.List;

import ticketera.ordenes.aplicacion.PublicadorOrdenes.Publicacion;
import ticketera.ordenes.aplicacion.ReservasDeInventario.Reserva;
import ticketera.ordenes.dominio.OrdenCreada;
import ticketera.ordenes.dominio.ReglasSolicitud;
import ticketera.ordenes.dominio.SolicitudOrden;

/**
 * CrearOrden valida la solicitud, reserva el asiento en Inventario con la idempotency_key como request_id y solo
 * después publica OrdenCreada. Si la reserva falla no publica; si Kafka falla, el reintento con la misma clave recibe
 * de Inventario la misma reserva. No confirma la reserva: vence sola a los diez minutos
 */
public class CrearOrden implements CasoCrearOrden {

    private final ReservasDeInventario reservas;
    private final PublicadorOrdenes publicador;
    private final Clock reloj;

    /** CrearOrden recibe Inventario, el publicador y el reloj de la fecha del evento */
    public CrearOrden(ReservasDeInventario reservas, PublicadorOrdenes publicador, Clock reloj) {
        this.reservas = reservas;
        this.publicador = publicador;
        this.reloj = reloj;
    }

    /** ejecutar devuelve la orden registrada o lanza la excepción del paso que falló */
    @Override
    public OrdenRegistrada ejecutar(SolicitudOrden solicitud, String compradorId) {
        List<String> errores = ReglasSolicitud.errores(solicitud);
        if (!errores.isEmpty()) {
            throw new SolicitudInvalidaException(errores);
        }
        Reserva reserva = reservas.reservar(
                solicitud.eventoId(), solicitud.asiento(), solicitud.idempotencyKey(), compradorId);
        OrdenCreada evento = OrdenCreada.desde(solicitud, reloj.instant());
        Publicacion publicacion = publicador.publicar(evento);
        return new OrdenRegistrada(evento, reserva, publicacion);
    }
}
