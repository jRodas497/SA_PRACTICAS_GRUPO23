package ticketera.ordenes.duplicados;

import java.util.function.Supplier;

// Opciones de la herramienta de duplicados. La clave solo se genera si no se indica: repetir la prueba con la
// misma clave produce el mismo ordenId. Su formato lo valida CrearOrden, igual que en una solicitud gRPC
public record OpcionesDuplicados(int veces, String idempotencyKey, int version) {

    static final int VECES_POR_DEFECTO = 100;
    // Tope contra errores de tipeo: la prueba pide 100 envíos, no millones
    static final int VECES_MAXIMAS = 1000;

    public static OpcionesDuplicados leer(String[] args, String versionEntorno, Supplier<String> claveNueva) {
        int veces = VECES_POR_DEFECTO;
        String clave = null;
        int version = version(versionEntorno == null ? "1" : versionEntorno, "ORDEN_ESQUEMA_VERSION");

        for (int i = 0; i < args.length; i += 2) {
            String opcion = args[i];
            if (!opcion.equals("--veces") && !opcion.equals("--idempotency-key") && !opcion.equals("--version")) {
                throw new IllegalArgumentException("opción desconocida: " + opcion);
            }
            if (i + 1 >= args.length) {
                throw new IllegalArgumentException(opcion + ": falta el valor");
            }
            String valor = args[i + 1];
            switch (opcion) {
                case "--veces" -> veces = veces(valor);
                case "--idempotency-key" -> clave = valor;
                default -> version = version(valor, "--version");
            }
        }
        return new OpcionesDuplicados(veces, clave != null ? clave : claveNueva.get(), version);
    }

    private static int veces(String valor) {
        try {
            int veces = Integer.parseInt(valor);
            if (veces >= 1 && veces <= VECES_MAXIMAS) {
                return veces;
            }
        } catch (NumberFormatException e) {
            // cae al mensaje de abajo
        }
        throw new IllegalArgumentException("--veces: debe ser un entero de 1 a " + VECES_MAXIMAS);
    }

    private static int version(String valor, String origen) {
        return switch (valor) {
            case "1" -> 1;
            case "2" -> 2;
            default -> throw new IllegalArgumentException(origen + ": debe ser 1 o 2");
        };
    }
}
