package ticketera.ordenes.observabilidad;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import io.micrometer.core.instrument.MeterRegistry;
import ticketera.ordenes.grpc.InterceptorDeComprador;

/** ConfiguracionDeObservabilidad registra los interceptores de métricas, registro y comprador */
@Configuration(proxyBeanMethods = false)
public class ConfiguracionDeObservabilidad {

    /** interceptorDeMetricas mide las llamadas atendidas */
    @Bean
    InterceptorDeMetricas interceptorDeMetricas(MeterRegistry registro) {
        return new InterceptorDeMetricas(registro);
    }

    /** interceptorDeRegistro escribe una línea por llamada */
    @Bean
    InterceptorDeRegistro interceptorDeRegistro() {
        return new InterceptorDeRegistro();
    }

    /** interceptorDeComprador publica x-comprador-id en el contexto */
    @Bean
    InterceptorDeComprador interceptorDeComprador() {
        return new InterceptorDeComprador();
    }
}
