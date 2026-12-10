package ticketera.catalogo.security;

import java.net.InetSocketAddress;
import java.time.Duration;
import java.util.Date;
import java.util.concurrent.atomic.AtomicInteger;

import com.nimbusds.jose.JWSAlgorithm;
import com.nimbusds.jose.JWSHeader;
import com.nimbusds.jose.crypto.RSASSASigner;
import com.nimbusds.jose.jwk.JWKSet;
import com.nimbusds.jose.jwk.RSAKey;
import com.nimbusds.jose.jwk.gen.RSAKeyGenerator;
import com.nimbusds.jwt.JWTClaimsSet;
import com.nimbusds.jwt.SignedJWT;
import com.sun.net.httpserver.HttpServer;
import org.junit.jupiter.api.Test;
import org.springframework.security.oauth2.jwt.JwtException;
import ticketera.catalogo.application.Plazo;

import static org.junit.jupiter.api.Assertions.*;

class JwksTimeoutTest {
    private final String issuer = "http://issuer.test/realms/ticketera";

    @Test
    void validaFirmaYReutilizaLlaves() throws Exception {
        var llave = new RSAKeyGenerator(2048).keyID("prueba").generate();
        var llamadas = new AtomicInteger();
        var servidor = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        servidor.createContext("/jwks", intercambio -> {
            llamadas.incrementAndGet();
            byte[] respuesta = new JWKSet(llave.toPublicJWK()).toString().getBytes(java.nio.charset.StandardCharsets.UTF_8);
            intercambio.getResponseHeaders().add("Content-Type", "application/json");
            intercambio.sendResponseHeaders(200, respuesta.length);
            intercambio.getResponseBody().write(respuesta);
            intercambio.close();
        });
        servidor.start();
        try {
            var decoder = new SeguridadHttp().jwtDecoder(issuer, url(servidor), "catalogo", 500);
            var token = token(llave);
            assertEquals("test", decoder.decode(token).getSubject());
            assertEquals("test", decoder.decode(token).getSubject());
            assertEquals(1, llamadas.get());
        } finally {
            servidor.stop(0);
        }
    }

    @Test
    void limitaEsperaCuandoElServidorJwksEsLento() throws Exception {
        var llave = new RSAKeyGenerator(2048).keyID("lenta").generate();
        var servidor = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        servidor.createContext("/jwks", intercambio -> {
            try { Thread.sleep(2000); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
            intercambio.close();
        });
        servidor.start();
        try {
            var decoder = new SeguridadHttp().jwtDecoder(issuer, url(servidor), "catalogo", 1000);
            String token = token(llave);
            Plazo.iniciar(Duration.ofMillis(200));
            long inicio = System.nanoTime();
            assertThrows(JwtException.class, () -> decoder.decode(token));
            assertTrue(Duration.ofNanos(System.nanoTime() - inicio).toMillis() < 1500,
                    "La consulta JWKS debe fallar sin esperar toda la demora del servidor");
        } finally {
            Plazo.limpiar();
            servidor.stop(0);
        }
    }

    private String url(HttpServer servidor) {
        return "http://127.0.0.1:" + servidor.getAddress().getPort() + "/jwks";
    }

    private String token(RSAKey llave) throws Exception {
        var claims = new JWTClaimsSet.Builder().issuer(issuer).subject("test").audience("catalogo")
                .expirationTime(new Date(System.currentTimeMillis() + 60000)).build();
        var token = new SignedJWT(new JWSHeader.Builder(JWSAlgorithm.RS256).keyID(llave.getKeyID()).build(), claims);
        token.sign(new RSASSASigner(llave));
        return token.serialize();
    }
}
