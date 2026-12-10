package ticketera.catalogo.application;

import java.time.Duration;
import java.util.OptionalLong;

/** Plazo de la petición en curso, independiente del transporte que lo fija. */
public final class Plazo {
    private static final ThreadLocal<Long> LIMITE_NANOS = new ThreadLocal<>();

    private Plazo() {}

    public static void iniciar(Duration duracion) {
        LIMITE_NANOS.set(System.nanoTime() + duracion.toNanos());
    }

    public static void limpiar() {
        LIMITE_NANOS.remove();
    }

    /** Milisegundos restantes; vacío si la petición no tiene plazo. */
    public static OptionalLong restanteMs() {
        Long limite = LIMITE_NANOS.get();
        return limite == null ? OptionalLong.empty()
                : OptionalLong.of(Duration.ofNanos(limite - System.nanoTime()).toMillis());
    }
}
