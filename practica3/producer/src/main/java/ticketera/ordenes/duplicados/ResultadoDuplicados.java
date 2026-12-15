package ticketera.ordenes.duplicados;

// Resultado de la herramienta de duplicados. enviados cuenta los intentos y confirmados los que Kafka confirmó
// con acks=all; partición y offsets son null si no se confirmó ninguno. Hay éxito solo si no hubo error
public record ResultadoDuplicados(String ordenId, String idempotencyKey, int enviados, int confirmados,
        Integer particion, Long offsetInicial, Long offsetFinal, String error) {

    public boolean exitoso() {
        return error == null;
    }

    // Una sola línea JSON con los campos acordados con el integrante 3; "error" aparece solo si falló
    public String json() {
        StringBuilder json = new StringBuilder("{")
                .append("\"ordenId\":").append(texto(ordenId))
                .append(",\"idempotencyKey\":").append(texto(idempotencyKey))
                .append(",\"enviados\":").append(enviados)
                .append(",\"confirmados\":").append(confirmados)
                .append(",\"particion\":").append(particion)
                .append(",\"offsetInicial\":").append(offsetInicial)
                .append(",\"offsetFinal\":").append(offsetFinal);
        if (error != null) {
            json.append(",\"error\":").append(texto(error));
        }
        return json.append('}').toString();
    }

    private static String texto(String valor) {
        StringBuilder s = new StringBuilder("\"");
        for (char c : valor.toCharArray()) {
            switch (c) {
                case '"' -> s.append("\\\"");
                case '\\' -> s.append("\\\\");
                case '\n' -> s.append("\\n");
                case '\r' -> s.append("\\r");
                case '\t' -> s.append("\\t");
                default -> s.append(c < 0x20 ? String.format("\\u%04x", (int) c) : String.valueOf(c));
            }
        }
        return s.append('"').toString();
    }
}
