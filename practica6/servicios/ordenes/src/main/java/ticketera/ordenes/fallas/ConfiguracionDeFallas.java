package ticketera.ordenes.fallas;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

/** ConfiguracionDeFallas crea las fallas controladas y avisa en el arranque si quedaron activas */
@Configuration(proxyBeanMethods = false)
@EnableConfigurationProperties(PropiedadesDeFallas.class)
public class ConfiguracionDeFallas {

    /** LOG deja el aviso de arranque con fallas */
    private static final Logger LOG = LoggerFactory.getLogger(ConfiguracionDeFallas.class);

    /** fallasControladas crea el componente con las variables leídas */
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
