package ticketera.ordenes.aplicacion;

import ticketera.ordenes.dominio.SolicitudOrden;

/** CasoCrearOrden es el caso de uso que atiende OrdenesService; tiene una versión simple y otra instrumentada */
public interface CasoCrearOrden {

    /** ejecutar valida, reserva y publica la orden del comprador */
    OrdenRegistrada ejecutar(SolicitudOrden solicitud, String compradorId);
}
