package gt.usac.sa.benchmark.data;

import java.io.IOException;
import java.nio.file.Path;
import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeFormatterBuilder;
import java.time.format.DateTimeParseException;
import java.time.format.ResolverStyle;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

/** Carga el archivo una vez, conserva su orden y crea un índice para consultas. */
@Component
public class EventosMemoria {
    private static final int MINIMO_EVENTOS = 50;
    private static final DateTimeFormatter FECHA_UTC = new DateTimeFormatterBuilder()
            .appendPattern("uuuu-MM-dd'T'HH:mm:ss'Z'")
            .toFormatter(Locale.ROOT).withResolverStyle(ResolverStyle.STRICT);
    private final List<EventoDato> ordenados;
    private final Map<String, EventoDato> porId;

    public EventosMemoria(@Value("${benchmark.eventos.path}") String archivo) throws IOException {
        JsonNode raiz = new ObjectMapper().readTree(Path.of(archivo));
        if (raiz == null || !raiz.isArray() || raiz.size() < MINIMO_EVENTOS) {
            throw new IllegalArgumentException("El dataset debe ser un arreglo de al menos 50 eventos");
        }
        var lista = new ArrayList<EventoDato>(raiz.size());
        var indice = new HashMap<String, EventoDato>();
        for (JsonNode elemento : raiz) {
            String id = texto(elemento, "id");
            if (id.isEmpty()) throw new IllegalArgumentException("ID vacío en el dataset");
            String fecha = texto(elemento, "fecha");
            try {
                LocalDateTime.parse(fecha, FECHA_UTC);
            } catch (DateTimeParseException ex) {
                throw new IllegalArgumentException("Fecha UTC inválida en el dataset", ex);
            }
            var evento = new EventoDato(id, texto(elemento, "nombre"), texto(elemento, "descripcion"),
                    fecha, texto(elemento, "ubicacion"));
            if (indice.putIfAbsent(id, evento) != null) throw new IllegalArgumentException("ID duplicado en el dataset");
            lista.add(evento);
        }
        ordenados = List.copyOf(lista);
        porId = Map.copyOf(indice);
    }

    private static String texto(JsonNode nodo, String campo) {
        JsonNode valor = nodo.get(campo);
        if (valor == null || !valor.isString()) throw new IllegalArgumentException("Campo inválido o ausente: " + campo);
        return valor.asString();
    }

    public Optional<EventoDato> obtener(String id) {
        return Optional.ofNullable(porId.get(id));
    }

    public List<EventoDato> primeros50() {
        return ordenados.subList(0, MINIMO_EVENTOS);
    }

    public int total() {
        return ordenados.size();
    }
}
