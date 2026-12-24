package ticketera.ordenes.dominio;

import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;

/** ReglasSolicitud valida CrearOrden; el asiento acepta los asiento_id de Inventario, que son UUID en minúsculas */
public final class ReglasSolicitud {

    /** EVENTO_ID es el formato del id del evento */
    private static final Pattern EVENTO_ID = Pattern.compile("[A-Za-z0-9_-]{1,64}");

    /** ASIENTO es el formato del asiento: un UUID de Inventario o un código como NORTE-F05-12 */
    private static final Pattern ASIENTO = Pattern.compile("[A-Za-z0-9-]{1,64}");

    /** MONEDA es el código ISO 4217 */
    private static final Pattern MONEDA = Pattern.compile("[A-Z]{3}");

    /** CLAVE es el formato de la idempotency_key */
    private static final Pattern CLAVE = Pattern.compile("[A-Za-z0-9_-]{8,128}");

    /** METODO_PAGO es el formato del método de pago opcional */
    private static final Pattern METODO_PAGO = Pattern.compile("[A-Z_]{1,32}");

    /** ReglasSolicitud es privado porque la clase solo tiene métodos estáticos */
    private ReglasSolicitud() {
    }

    /** errores devuelve un mensaje "campo: regla" por cada campo inválido, o una lista vacía */
    public static List<String> errores(SolicitudOrden s) {
        List<String> errores = new ArrayList<>();
        if (!cumple(EVENTO_ID, s.eventoId())) {
            errores.add("evento_id: debe tener de 1 a 64 caracteres A-Z, a-z, 0-9, - o _");
        }
        if (!cumple(ASIENTO, s.asiento())) {
            errores.add("asiento: debe tener de 1 a 64 caracteres A-Z, a-z, 0-9 o -");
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
        if (s.metodoPago() != null && !cumple(METODO_PAGO, s.metodoPago())) {
            errores.add("metodo_pago: debe tener de 1 a 32 caracteres A-Z o _");
        }
        return List.copyOf(errores);
    }

    /** cumple indica si el valor existe y coincide completo con el patrón */
    private static boolean cumple(Pattern patron, String valor) {
        return valor != null && patron.matcher(valor).matches();
    }
}
