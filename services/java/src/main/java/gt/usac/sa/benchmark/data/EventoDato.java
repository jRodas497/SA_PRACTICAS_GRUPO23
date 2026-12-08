package gt.usac.sa.benchmark.data;

/** Datos originales del evento, sin lógica de transporte ni persistencia. */
public record EventoDato(String id, String nombre, String descripcion, String fecha, String ubicacion) {
}
