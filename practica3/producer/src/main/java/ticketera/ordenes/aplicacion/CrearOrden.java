package ticketera.ordenes.aplicacion;

import java.time.Clock;
import java.util.List;

import ticketera.ordenes.aplicacion.PublicadorOrdenes.Publicacion;
import ticketera.ordenes.dominio.OrdenCreada;
import ticketera.ordenes.dominio.ReglasSolicitud;
import ticketera.ordenes.dominio.SolicitudOrden;

// Caso de uso CrearOrden: valida, arma OrdenCreada y la publica. Solo devuelve resultado si la publicación se
// confirmó; cualquier error del publicador sale tal cual. No cobra ni guarda estado
public class CrearOrden {

    private final PublicadorOrdenes publicador;
    private final Clock reloj;

    public CrearOrden(PublicadorOrdenes publicador, Clock reloj) {
        this.publicador = publicador;
        this.reloj = reloj;
    }

    public OrdenRegistrada ejecutar(SolicitudOrden solicitud) {
        List<String> errores = ReglasSolicitud.errores(solicitud);
        if (!errores.isEmpty()) {
            throw new SolicitudInvalidaException(errores);
        }
        OrdenCreada evento = OrdenCreada.desde(solicitud, reloj.instant());
        Publicacion publicacion = publicador.publicar(evento);
        return new OrdenRegistrada(evento, publicacion);
    }

    // Evento publicado y dónde quedó escrito
    public record OrdenRegistrada(OrdenCreada evento, Publicacion publicacion) {
    }
}
