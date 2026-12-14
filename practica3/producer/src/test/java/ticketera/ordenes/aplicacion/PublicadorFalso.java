package ticketera.ordenes.aplicacion;

import java.util.ArrayList;
import java.util.List;

import ticketera.ordenes.dominio.OrdenCreada;

// Doble de prueba del puerto: guarda lo publicado y responde con una confirmación fija o con el error indicado
public class PublicadorFalso implements PublicadorOrdenes {

    public final List<OrdenCreada> publicados = new ArrayList<>();
    private RuntimeException fallo;
    private long siguienteOffset;

    // La próxima publicación lanza este error en lugar de confirmar
    public void fallarCon(RuntimeException error) {
        this.fallo = error;
    }

    @Override
    public Publicacion publicar(OrdenCreada evento) {
        if (fallo != null) {
            throw fallo;
        }
        publicados.add(evento);
        return new Publicacion("ordenes.creadas", 1, siguienteOffset++, 1);
    }
}
