package ticketera.ordenes.prueba;

import java.util.List;
import java.util.concurrent.TimeUnit;

import io.opentelemetry.api.trace.propagation.W3CTraceContextPropagator;
import io.opentelemetry.context.propagation.ContextPropagators;
import io.opentelemetry.sdk.OpenTelemetrySdk;
import io.opentelemetry.sdk.testing.exporter.InMemorySpanExporter;
import io.opentelemetry.sdk.trace.SdkTracerProvider;
import io.opentelemetry.sdk.trace.data.SpanData;
import io.opentelemetry.sdk.trace.export.SimpleSpanProcessor;

/** TrazasDePrueba es un SDK de OpenTelemetry con propagación W3C que guarda en memoria cada span terminado */
public final class TrazasDePrueba implements AutoCloseable {

    private final InMemorySpanExporter exportador = InMemorySpanExporter.create();

    private final OpenTelemetrySdk sdk = OpenTelemetrySdk.builder()
            .setTracerProvider(SdkTracerProvider.builder()
                    .addSpanProcessor(SimpleSpanProcessor.create(exportador))
                    .build())
            .setPropagators(ContextPropagators.create(W3CTraceContextPropagator.getInstance()))
            .build();

    /** sdk devuelve el SDK que usan las piezas probadas */
    public OpenTelemetrySdk sdk() {
        return sdk;
    }

    /** esperarTerminados espera hasta cinco segundos a que haya al menos esa cantidad de spans cerrados */
    public List<SpanData> esperarTerminados(int cantidad) {
        long limite = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
        while (exportador.getFinishedSpanItems().size() < cantidad && System.nanoTime() < limite) {
            try {
                Thread.sleep(5);
            } catch (InterruptedException interrumpida) {
                Thread.currentThread().interrupt();
                throw new AssertionError(interrumpida);
            }
        }
        return exportador.getFinishedSpanItems();
    }

    /** limpiar descarta los spans guardados */
    public void limpiar() {
        exportador.reset();
    }

    /** close cierra el SDK */
    @Override
    public void close() {
        sdk.close();
    }
}
