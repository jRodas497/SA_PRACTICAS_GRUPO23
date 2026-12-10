package ticketera.catalogo.application;

public class PlazoAgotadoException extends RuntimeException {
    public PlazoAgotadoException() {
        super("Plazo de la peticion agotado");
    }
}
