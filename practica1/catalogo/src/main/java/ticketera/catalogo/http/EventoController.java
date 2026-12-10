package ticketera.catalogo.http;

import java.net.URI;
import java.time.Instant;
import java.util.List;

import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
import ticketera.catalogo.application.CatalogoService;
import ticketera.catalogo.domain.Evento;

/** Adaptador HTTP/JSON: el negocio permanece en CatalogoService. */
@RestController
@RequestMapping("/eventos")
@ConditionalOnProperty(name = "catalogo.http.enabled", havingValue = "true")
public class EventoController {
    private final CatalogoService catalogo;

    public EventoController(CatalogoService catalogo) {
        this.catalogo = catalogo;
    }

    public record CrearEventoBody(String nombre, String descripcion, Instant fecha, String ubicacion) {}
    public record ListaEventos(List<Evento> eventos) {}

    @GetMapping
    public ListaEventos listar() {
        return new ListaEventos(catalogo.listar());
    }

    @GetMapping("/{id}")
    public Evento obtener(@PathVariable String id) {
        return catalogo.obtener(id);
    }

    @PostMapping
    public ResponseEntity<Evento> crear(@RequestBody CrearEventoBody body) {
        if (body == null) throw new IllegalArgumentException("Cuerpo obligatorio");
        var evento = catalogo.crear(body.nombre(), body.descripcion(), body.fecha(), body.ubicacion());
        return ResponseEntity.created(URI.create("/eventos/" + evento.id())).body(evento);
    }

    @PatchMapping("/{id}/cancelar")
    public Evento cancelar(@PathVariable String id) {
        return catalogo.cancelar(id);
    }
}
