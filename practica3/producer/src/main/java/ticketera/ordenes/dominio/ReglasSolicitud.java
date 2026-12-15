package ticketera.ordenes.dominio;

import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;

// Reglas de validación de CrearOrden definidas en docs/contratos.md; no recorta espacios ni cambia mayúsculas
public final class ReglasSolicitud {

    private static final Pattern EVENTO_ID = Pattern.compile("[A-Za-z0-9_-]{1,64}");
    private static final Pattern ASIENTO = Pattern.compile("[A-Z0-9-]{1,32}");
    private static final Pattern MONEDA = Pattern.compile("[A-Z]{3}");
    private static final Pattern CLAVE = Pattern.compile("[A-Za-z0-9_-]{8,128}");
    private static final Pattern METODO_PAGO = Pattern.compile("[A-Z_]{1,32}");

    private ReglasSolicitud() {
    }

    // Devuelve un mensaje "campo: regla" por cada campo inválido, en el orden del contrato; vacía si todo es válido
    public static List<String> errores(SolicitudOrden s) {
        List<String> errores = new ArrayList<>();
        if (!cumple(EVENTO_ID, s.eventoId())) {
            errores.add("evento_id: debe tener de 1 a 64 caracteres A-Z, a-z, 0-9, - o _");
        }
        if (!cumple(ASIENTO, s.asiento())) {
            errores.add("asiento: debe tener de 1 a 32 caracteres A-Z, 0-9 o -");
        }
        if (s.monto() <= 0) {
            errores.add("monto: debe ser mayor que 0");
        }
        if (!cumple(MONEDA, s.moneda())) {
            errores.add("moneda: debe tener 3 letras mayúsculas");
        }
        if (!cumple(CLAVE, s.idempotencyKey())) {
            errores.add("idempotency_key: debe tener de 8 a 128 caracteres A-Z, a-z, 0-9, - o _");
        }
        // metodo_pago es opcional: solo se valida si el cliente lo envió
        if (s.metodoPago() != null && !cumple(METODO_PAGO, s.metodoPago())) {
            errores.add("metodo_pago: debe tener de 1 a 32 caracteres A-Z o _");
        }
        return List.copyOf(errores);
    }

    private static boolean cumple(Pattern patron, String valor) {
        return valor != null && patron.matcher(valor).matches();
    }
}
