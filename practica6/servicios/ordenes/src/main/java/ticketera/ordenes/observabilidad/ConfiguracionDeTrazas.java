package ticketera.ordenes.observabilidad;

import java.util.Map;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import io.opentelemetry.api.OpenTelemetry;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.context.Context;
import io.opentelemetry.sdk.OpenTelemetrySdk;
import io.opentelemetry.sdk.autoconfigure.AutoConfiguredOpenTelemetrySdk;
import io.opentelemetry.sdk.autoconfigure.spi.ConfigProperties;
import io.opentelemetry.sdk.trace.ReadWriteSpan;
import io.opentelemetry.sdk.trace.ReadableSpan;
import io.opentelemetry.sdk.trace.SdkTracerProviderBuilder;
import io.opentelemetry.sdk.trace.SpanProcessor;

/** ConfiguracionDeTrazas crea el SDK de OpenTelemetry con las variables OTEL_*, sin agente, y solo exporta trazas */
@Configuration(proxyBeanMethods = false)
public class ConfiguracionDeTrazas {

    /** INSTRUMENTACION es el nombre con el que se registran los spans manuales */
    public static final String INSTRUMENTACION = "ticketera.ordenes";

    /** LOG avisa cuando no hay destino de las trazas */
    private static final Logger LOG = LoggerFactory.getLogger(ConfiguracionDeTrazas.class);

    /** openTelemetry arma el SDK; close vacía el lote pendiente al apagar */
    @Bean(destroyMethod = "close")
    OpenTelemetrySdk openTelemetry() {
        OpenTelemetrySdk sdk = AutoConfiguredOpenTelemetrySdk.builder()
                .addPropertiesSupplier(ConfiguracionDeTrazas::valoresPorDefecto)
                .addPropertiesCustomizer(ConfiguracionDeTrazas::sinDestinoNoExporta)
                .addTracerProviderCustomizer(ConfiguracionDeTrazas::conservarSpansSinExportador)
                .disableShutdownHook()
                .build()
                .getOpenTelemetrySdk();
        LOG.info("Trazas configuradas con OpenTelemetry");
        return sdk;
    }

    /** tracer crea los spans manuales de Órdenes */
    @Bean
    Tracer tracer(OpenTelemetry openTelemetry) {
        return openTelemetry.getTracer(INSTRUMENTACION);
    }

    /** interceptorDeTrazas crea el span SERVER de cada llamada */
    @Bean
    InterceptorDeTrazas interceptorDeTrazas(OpenTelemetry openTelemetry) {
        return new InterceptorDeTrazas(openTelemetry);
    }

    /** valoresPorDefecto son los del contrato; las variables OTEL_* los reemplazan */
    static Map<String, String> valoresPorDefecto() {
        return Map.of(
                "otel.service.name", "ordenes",
                "otel.propagators", "tracecontext",
                "otel.traces.sampler", "parentbased_traceidratio",
                "otel.traces.sampler.arg", "1.0",
                "otel.metrics.exporter", "none",
                "otel.logs.exporter", "none");
    }

    /** sinDestinoNoExporta apaga el exportador cuando nadie indicó adónde mandar las trazas */
    static Map<String, String> sinDestinoNoExporta(ConfigProperties configuracion) {
        boolean conDestino = configuracion.getString("otel.exporter.otlp.endpoint") != null
                || configuracion.getString("otel.exporter.otlp.traces.endpoint") != null;
        boolean exportadorElegido = configuracion.getString("otel.traces.exporter") != null;
        if (conDestino || exportadorElegido) {
            return Map.of();
        }
        LOG.warn("Sin OTEL_EXPORTER_OTLP_ENDPOINT: las trazas se crean, pero no se exportan");
        return Map.of("otel.traces.exporter", "none");
    }

    /**
     * conservarSpansSinExportador agrega un procesador vacío cuando el exportador es none: sin ningún procesador el SDK
     * entrega un tracer que no crea spans, y entonces tampoco habría trace_id en los logs ni traceparent hacia afuera
     */
    static SdkTracerProviderBuilder conservarSpansSinExportador(SdkTracerProviderBuilder constructor,
            ConfigProperties configuracion) {
        if ("none".equals(configuracion.getString("otel.traces.exporter"))) {
            constructor.addSpanProcessor(new SinExportar());
        }
        return constructor;
    }

    /** SinExportar es un procesador que no hace nada con los spans terminados */
    static final class SinExportar implements SpanProcessor {

        /** onStart no hace nada */
        @Override
        public void onStart(Context padre, ReadWriteSpan span) {
        }

        /** isStartRequired indica que no necesita el inicio */
        @Override
        public boolean isStartRequired() {
            return false;
        }

        /** onEnd no hace nada */
        @Override
        public void onEnd(ReadableSpan span) {
        }

        /** isEndRequired indica que no necesita el final */
        @Override
        public boolean isEndRequired() {
            return false;
        }
    }
}
