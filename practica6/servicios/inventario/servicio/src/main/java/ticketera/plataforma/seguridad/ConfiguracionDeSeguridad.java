package ticketera.plataforma.seguridad;

import org.slf4j.LoggerFactory;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

/**
 * ConfiguracionDeSeguridad registra las propiedades, el validador y el interceptor de la autenticación y la autorización.
 * Con ticketera.seguridad.habilitada=false (solo en el clúster local de la práctica 6) registra en su lugar el
 * interceptor de identidad fija.
 */
@Configuration(proxyBeanMethods = false)
@EnableConfigurationProperties(PropiedadesDeSeguridad.class)
public class ConfiguracionDeSeguridad {

    /** HABILITADA es la propiedad que apaga la validación de tokens; si falta, la seguridad queda encendida */
    static final String HABILITADA = "ticketera.seguridad.habilitada";

    /** validadorDeToken crea el validador con las propiedades configuradas */
    @Bean
    @ConditionalOnProperty(name = HABILITADA, havingValue = "true", matchIfMissing = true)
    ValidadorDeToken validadorDeToken(PropiedadesDeSeguridad propiedades) {
        return new ValidadorDeToken(propiedades);
    }

    /** interceptorDeSeguridad crea el interceptor que se aplica a todos los servicios gRPC */
    @Bean
    @ConditionalOnProperty(name = HABILITADA, havingValue = "true", matchIfMissing = true)
    InterceptorDeSeguridad interceptorDeSeguridad(ValidadorDeToken validador) {
        return new InterceptorDeSeguridad(validador);
    }

    /** interceptorDeIdentidadFija reemplaza al de seguridad y lo avisa en el log de arranque */
    @Bean
    @ConditionalOnProperty(name = HABILITADA, havingValue = "false")
    InterceptorDeIdentidadFija interceptorDeIdentidadFija() {
        LoggerFactory.getLogger(ConfiguracionDeSeguridad.class).warn(
                "Seguridad deshabilitada (TICKETERA_SEGURIDAD_HABILITADA=false): no se validan tokens y el comprador"
                        + " sale de la metadata x-comprador-id");
        return new InterceptorDeIdentidadFija();
    }
}
