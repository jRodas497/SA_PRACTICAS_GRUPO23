package ticketera.ordenes.aplicacion;

import ticketera.ordenes.dominio.OrdenCreada;

/** PublicadorOrdenes es el puerto de salida hacia Kafka; regresa solo cuando la escritura quedó confirmada */
public interface PublicadorOrdenes {

    /** publicar escribe el evento o lanza PublicacionFallidaException */
    Publicacion publicar(OrdenCreada evento);

    /** Publicacion indica dónde quedó escrito el evento y con qué versión de OrdenCreada */
    record Publicacion(String topico, int particion, long offset, int versionEsquema) {
    }
}
