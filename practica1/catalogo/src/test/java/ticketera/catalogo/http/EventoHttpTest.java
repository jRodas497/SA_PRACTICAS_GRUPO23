package ticketera.catalogo.http;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.UUID;

import org.junit.jupiter.api.*;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Import;
import org.springframework.context.annotation.Primary;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.security.oauth2.jwt.BadJwtException;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.core.env.Environment;
import org.springframework.jdbc.core.simple.JdbcClient;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT,
        properties = {"spring.grpc.server.port=0", "catalogo.http.enabled=true", "spring.main.allow-bean-definition-overriding=true"})
@Import(EventoHttpTest.DecoderPrueba.class)
@EnabledIfEnvironmentVariable(named = "CATALOGO_DB_TEST", matches = "true")
class EventoHttpTest {
    @TestConfiguration
    static class DecoderPrueba {
        @Bean @Primary JwtDecoder decoderPrueba() {
            return token -> {
                if (!List.of("comprador", "organizador", "administrador").contains(token))
                    throw new BadJwtException("token invalido");
                return Jwt.withTokenValue(token).header("alg", "RS256").subject("test")
                        .issuedAt(Instant.now()).expiresAt(Instant.now().plusSeconds(300))
                        .claim("realm_access", Map.of("roles", List.of(token))).build();
            };
        }
    }
    @Autowired Environment environment;
    @Autowired JdbcClient jdbc;
    private final ObjectMapper mapper = new ObjectMapper();
    private HttpClient cliente;

    @BeforeEach
    void preparar() {
        jdbc.sql("DELETE FROM eventos").update();
        cliente = HttpClient.newHttpClient();
    }

    @AfterEach
    void limpiar() {
        cliente.close();
        jdbc.sql("DELETE FROM eventos").update();
    }

    private HttpResponse<String> llamar(String metodo, String ruta, String body) throws Exception {
        return llamarComo(metodo, ruta, body, "administrador");
    }

    private HttpResponse<String> llamarComo(String metodo, String ruta, String body, String token) throws Exception {
        var builder = HttpRequest.newBuilder(URI.create("http://127.0.0.1:"
                + environment.getProperty("local.server.port") + ruta)).timeout(Duration.ofSeconds(10));
        if (token != null) builder.header("Authorization", "Bearer " + token);
        if (body != null) builder.header("Content-Type", "application/json");
        return cliente.send(builder.method(metodo, body == null ? HttpRequest.BodyPublishers.noBody()
                : HttpRequest.BodyPublishers.ofString(body)).build(), HttpResponse.BodyHandlers.ofString());
    }

    private JsonNode json(HttpResponse<String> response) {
        return mapper.readTree(response.body());
    }

    @Test
    void autenticaYAplicaMatrizDePermisos() throws Exception {
        assertEquals(401, llamarComo("GET", "/eventos", null, null).statusCode());
        assertEquals(401, llamarComo("GET", "/eventos", null, "invalido").statusCode());
        String id = UUID.randomUUID().toString();
        String body = "{\"nombre\":\"Evento\",\"fecha\":\"2026-12-05T00:00:00Z\",\"ubicacion\":\"GT\"}";
        for (String rol : List.of("comprador", "organizador", "administrador")) {
            assertEquals(200, llamarComo("GET", "/eventos", null, rol).statusCode());
            assertEquals(404, llamarComo("GET", "/eventos/" + id, null, rol).statusCode());
            assertEquals(rol.equals("comprador") ? 403 : 201,
                    llamarComo("POST", "/eventos", body, rol).statusCode());
            assertEquals(rol.equals("administrador") ? 404 : 403,
                    llamarComo("PATCH", "/eventos/" + id + "/cancelar", null, rol).statusCode());
        }
    }

    @Test
    void corsPermiteFrontendSinSaltarAutenticacion() throws Exception {
        var url = URI.create("http://127.0.0.1:" + environment.getProperty("local.server.port") + "/eventos");
        var preflight = HttpRequest.newBuilder(url).header("Origin", "http://localhost:3000")
                .header("Access-Control-Request-Method", "GET")
                .header("Access-Control-Request-Headers", "authorization")
                .method("OPTIONS", HttpRequest.BodyPublishers.noBody()).build();
        var permitido = cliente.send(preflight, HttpResponse.BodyHandlers.ofString());
        assertEquals(200, permitido.statusCode());
        assertEquals("http://localhost:3000", permitido.headers().firstValue("Access-Control-Allow-Origin").orElseThrow());
        var sinToken = HttpRequest.newBuilder(url).header("Origin", "http://localhost:3000").GET().build();
        var rechazo = cliente.send(sinToken, HttpResponse.BodyHandlers.ofString());
        assertEquals(401, rechazo.statusCode());
        assertEquals("http://localhost:3000", rechazo.headers().firstValue("Access-Control-Allow-Origin").orElseThrow());
        var otroOrigen = HttpRequest.newBuilder(url).header("Origin", "http://otro.example")
                .header("Access-Control-Request-Method", "GET")
                .method("OPTIONS", HttpRequest.BodyPublishers.noBody()).build();
        assertEquals(403, cliente.send(otroOrigen, HttpResponse.BodyHandlers.ofString()).statusCode());
    }

    @Test
    void cicloCompletoRestJsonSobrePostgres() throws Exception {
        assertEquals(0, json(llamar("GET", "/eventos", null)).get("eventos").size());
        var creado = llamar("POST", "/eventos", """
                {"nombre":"Concierto", "fecha":"2026-12-05T00:30:00Z", "ubicacion":"Guatemala"}
                """);
        assertEquals(201, creado.statusCode());
        var evento = json(creado);
        var ruta = "/eventos/" + evento.get("id").asText();
        assertEquals(ruta, creado.headers().firstValue("Location").orElseThrow());
        assertEquals("ACTIVO", evento.get("estado").asText());
        assertEquals("2026-12-05T00:30:00Z", evento.get("fecha").asText());
        assertEquals(evento, json(llamar("GET", ruta, null)));
        var cancelado = llamar("PATCH", ruta + "/cancelar", null);
        assertEquals(200, cancelado.statusCode());
        assertEquals("CANCELADO", json(cancelado).get("estado").asText());
        assertEquals(json(cancelado), json(llamar("PATCH", ruta + "/cancelar", null)));
        assertEquals(json(cancelado), json(llamar("GET", "/eventos", null)).get("eventos").get(0));
    }

    @Test
    void rechazaJsonYDatosInvalidosSinEscribir() throws Exception {
        for (String body : new String[]{"{", "null", "{}",
                "{\"nombre\":\"Evento\",\"fecha\":\"no-fecha\",\"ubicacion\":\"GT\"}",
                "{\"nombre\":\" \",\"fecha\":\"2026-12-05T00:00:00Z\",\"ubicacion\":\"GT\"}"}) {
            var response = llamar("POST", "/eventos", body);
            assertEquals(400, response.statusCode(), response.body());
            assertEquals("INVALID_ARGUMENT", json(response).get("codigo").asText());
        }
        assertEquals(0, json(llamar("GET", "/eventos", null)).get("eventos").size());
    }

    @Test
    void diferenciaIdInvalidoEInexistente() throws Exception {
        for (String sufijo : new String[]{"", "/cancelar"}) {
            var metodo = sufijo.isEmpty() ? "GET" : "PATCH";
            assertEquals(400, llamar(metodo, "/eventos/1-1-1-1-1" + sufijo, null).statusCode());
            assertEquals(404, llamar(metodo, "/eventos/" + UUID.randomUUID() + sufijo, null).statusCode());
        }
    }
}
