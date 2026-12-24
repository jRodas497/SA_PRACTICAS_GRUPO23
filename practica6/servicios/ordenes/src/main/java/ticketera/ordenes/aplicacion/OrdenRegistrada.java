package ticketera.ordenes.aplicacion;

import ticketera.ordenes.aplicacion.PublicadorOrdenes.Publicacion;
import ticketera.ordenes.aplicacion.ReservasDeInventario.Reserva;
import ticketera.ordenes.dominio.OrdenCreada;

/** OrdenRegistrada es el resultado de CrearOrden: el evento publicado, la reserva y dónde quedó escrito */
public record OrdenRegistrada(OrdenCreada evento, Reserva reserva, Publicacion publicacion) {
}
