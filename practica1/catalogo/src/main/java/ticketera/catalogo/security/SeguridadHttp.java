package ticketera.catalogo.security;

import java.io.IOException;
import java.util.Collection;
import java.util.Map;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.convert.converter.Converter;
import org.springframework.http.HttpMethod;
import org.springframework.http.client.ClientHttpRequestFactory;
import org.springframework.http.client.SimpleClientHttpRequestFactory;
import org.springframework.web.client.RestTemplate;
import ticketera.catalogo.application.Plazo;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.core.GrantedAuthority;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.oauth2.core.DelegatingOAuth2TokenValidator;
import org.springframework.security.oauth2.core.OAuth2Error;
import org.springframework.security.oauth2.core.OAuth2TokenValidator;
import org.springframework.security.oauth2.core.OAuth2TokenValidatorResult;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.security.oauth2.jwt.JwtValidators;
import org.springframework.security.oauth2.jwt.NimbusJwtDecoder;
import org.springframework.security.oauth2.server.resource.authentication.JwtAuthenticationConverter;
import org.springframework.security.web.SecurityFilterChain;
import org.springframework.web.cors.CorsConfiguration;
import org.springframework.web.cors.CorsConfigurationSource;
import org.springframework.web.cors.UrlBasedCorsConfigurationSource;

@Configuration
public class SeguridadHttp {
    @Bean
    SecurityFilterChain seguridad(HttpSecurity http) throws Exception {
        var converter = new JwtAuthenticationConverter();
        converter.setJwtGrantedAuthoritiesConverter(roles());
        return http.cors(org.springframework.security.config.Customizer.withDefaults())
                .csrf(csrf -> csrf.disable())
                .sessionManagement(s -> s.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
                .authorizeHttpRequests(a -> a
                        .requestMatchers(HttpMethod.GET, "/eventos", "/eventos/*")
                            .hasAnyRole("comprador", "organizador", "administrador")
                        .requestMatchers(HttpMethod.POST, "/eventos")
                            .hasAnyRole("organizador", "administrador")
                        .requestMatchers(HttpMethod.PATCH, "/eventos/*/cancelar")
                            .hasRole("administrador")
                        .anyRequest().denyAll())
                .oauth2ResourceServer(o -> o.jwt(j -> j.jwtAuthenticationConverter(converter)))
                .build();
    }

    @Bean
    CorsConfigurationSource corsConfigurationSource(
            @Value("${catalogo.cors.origin}") String origin) {
        var config = new CorsConfiguration();
        config.setAllowedOrigins(java.util.List.of(origin));
        config.setAllowedMethods(java.util.List.of("GET", "POST", "PATCH"));
        config.setAllowedHeaders(java.util.List.of("Authorization", "Content-Type", "X-Timeout-Ms"));
        var source = new UrlBasedCorsConfigurationSource();
        source.registerCorsConfiguration("/eventos", config);
        source.registerCorsConfiguration("/eventos/**", config);
        return source;
    }

    private Converter<Jwt, Collection<GrantedAuthority>> roles() {
        return jwt -> {
            Map<String, Object> acceso = jwt.getClaimAsMap("realm_access");
            Object valor = acceso == null ? null : acceso.get("roles");
            if (!(valor instanceof Collection<?> lista)) return java.util.List.of();
            return lista.stream().filter(String.class::isInstance).map(String.class::cast)
                    .<GrantedAuthority>map(rol -> new SimpleGrantedAuthority("ROLE_" + rol)).toList();
        };
    }

    @Bean
    JwtDecoder jwtDecoder(@Value("${catalogo.jwt.issuer}") String issuer,
                          @Value("${catalogo.jwt.jwks-url}") String jwks,
                          @Value("${catalogo.jwt.audience}") String audience,
                          @Value("${catalogo.jwt.jwks-timeout-ms}") int timeoutMs) {
        if (timeoutMs <= 0) throw new IllegalArgumentException("El timeout JWKS debe ser positivo");
        // Se crea una fábrica por solicitud para no compartir límites mutables entre hilos.
        ClientHttpRequestFactory factory = (uri, metodo) -> {
            var restante = Plazo.restanteMs();
            if (restante.isPresent() && restante.getAsLong() <= 0)
                throw new IOException("Plazo agotado antes de consultar JWKS");
            int espera = restante.isPresent() ? (int) Math.min(timeoutMs, restante.getAsLong()) : timeoutMs;
            var conexion = new SimpleClientHttpRequestFactory();
            conexion.setConnectTimeout(espera);
            conexion.setReadTimeout(espera);
            return conexion.createRequest(uri, metodo);
        };
        var cliente = new RestTemplate(factory);
        var decoder = NimbusJwtDecoder.withJwkSetUri(jwks)
                .jwsAlgorithm(org.springframework.security.oauth2.jose.jws.SignatureAlgorithm.RS256)
                .restOperations(cliente).build();
        OAuth2TokenValidator<Jwt> claims = jwt -> jwt.getExpiresAt() != null
                && jwt.getAudience() != null && jwt.getAudience().contains(audience)
                ? OAuth2TokenValidatorResult.success()
                : OAuth2TokenValidatorResult.failure(new OAuth2Error("invalid_token"));
        decoder.setJwtValidator(new DelegatingOAuth2TokenValidator<>(JwtValidators.createDefaultWithIssuer(issuer), claims));
        return decoder;
    }
}
