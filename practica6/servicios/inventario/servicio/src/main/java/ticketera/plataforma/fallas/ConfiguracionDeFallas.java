package ticketera.plataforma.fallas;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

/** ConfiguracionDeFallas crea las fallas controladas y deja en el log de arranque si quedaron activas */
@Configuration(proxyBeanMethods = false)
@EnableConfigurationProperties(PropiedadesDeFallas.class)
public class ConfiguracionDeFallas {

    private static final Logger LOG = LoggerFactory.getLogger(ConfiguracionDeFallas.class);

    /** fallasControladas avisa al arrancar con fallas, porque un servicio así no está en su estado normal */
    @Bean
    FallasControladas fallasControladas(PropiedadesDeFallas propiedades) {
        FallasControladas fallas = new FallasControladas(propiedades);
        if (fallas.activas()) {
            LOG.warn("Arranca con fallas controladas: {}={} y {}={}", FallasControladas.VARIABLE_LATENCIA,
                    propiedades.latencia(), FallasControladas.VARIABLE_ERRORES, propiedades.tasaErrores());
        }
        return fallas;
    }
}
