package ticketera.catalogo.application;

/** Ausencia de un evento, sin vincular el negocio a HTTP o gRPC. */
public class EventoNoEncontradoException extends RuntimeException {
    public EventoNoEncontradoException() {
        super("Evento inexistente");
    }
}
