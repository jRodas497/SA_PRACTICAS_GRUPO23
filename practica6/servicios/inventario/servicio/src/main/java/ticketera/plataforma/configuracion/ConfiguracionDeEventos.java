package ticketera.plataforma.configuracion;

import java.time.Clock;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.transaction.PlatformTransactionManager;
import ticketera.plataforma.eventos.ConversorDeEventos;
import ticketera.plataforma.eventos.EsquemasDeEventos;
import ticketera.plataforma.outbox.PendientesJdbc;
import ticketera.plataforma.outbox.ProductorKafkaAvro;
import ticketera.plataforma.outbox.PropiedadesDeEventos;
import ticketera.plataforma.outbox.PublicadorDeOutbox;

/**
 * ConfiguracionDeEventos ensambla el publicador único de las tablas outbox. Con ticketera.eventos.habilitado=false no se
 * crea: los eventos quedan guardados en la Outbox sin publicarse. La práctica 6 lo apaga porque su flujo no consume
 * ReservaCreada y así Inventario no depende de un registro de esquemas.
 */
@Configuration(proxyBeanMethods = false)
@ConditionalOnProperty(name = "ticketera.eventos.habilitado", havingValue = "true", matchIfMissing = true)
@EnableConfigurationProperties(PropiedadesDeEventos.class)
public class ConfiguracionDeEventos {

    /** publicadorDeOutbox crea el publicador, lo arranca con la aplicación y lo detiene antes de cerrar la base */
    @Bean(initMethod = "iniciar", destroyMethod = "detener")
    PublicadorDeOutbox publicadorDeOutbox(JdbcClient jdbc, PlatformTransactionManager gestor,
            PropiedadesDeEventos propiedades) {
        PendientesJdbc pendientes = new PendientesJdbc(jdbc, gestor, ModulosDePersistencia.NOMBRES,
                propiedades.refrescoTablas(), Clock.systemUTC());
        return new PublicadorDeOutbox(pendientes, new ConversorDeEventos(new EsquemasDeEventos()),
                ProductorKafkaAvro.conectadoA(propiedades), propiedades);
    }
}
