package ticketera.ordenes.aplicacion;

import ticketera.ordenes.dominio.OrdenCreada;

// Puerto de salida de CrearOrden: el caso de uso no sabe de Kafka. En pruebas se usa un doble y en producción el
// adaptador Kafka. Regresa solo cuando la escritura quedó confirmada; si no, lanza PublicacionFallidaException
public interface PublicadorOrdenes {

    Publicacion publicar(OrdenCreada evento);

    // Dónde quedó escrito el evento y con qué versión de OrdenCreada
    record Publicacion(String topico, int particion, long offset, int versionEsquema) {
    }
}
