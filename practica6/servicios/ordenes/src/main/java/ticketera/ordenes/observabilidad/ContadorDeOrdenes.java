package ticketera.ordenes.observabilidad;

import io.prometheus.metrics.core.datapoints.CounterDataPoint;
import io.prometheus.metrics.core.metrics.Counter;
import io.prometheus.metrics.model.registry.PrometheusRegistry;

/**
 * ContadorDeOrdenes publica ticketera_orders_created_total con la etiqueta service. Usa el cliente de Prometheus
 * directo porque Micrometer recorta el sufijo _created del nombre y lo dejaría como ticketera_orders_total
 */
public class ContadorDeOrdenes {

    /** NOMBRE es el nombre del contrato sin el sufijo _total, que agrega el formato de exposición */
    public static final String NOMBRE = "ticketera_orders_created";

    private final CounterDataPoint serie;

    /** ContadorDeOrdenes registra la serie del servicio en cero para que exista desde el arranque */
    public ContadorDeOrdenes(PrometheusRegistry registro, String servicio) {
        this.serie = Counter.builder()
                .name(NOMBRE)
                .help("Órdenes reservadas en Inventario y publicadas en Kafka")
                .labelNames("service")
                .withoutExemplars()
                .register(registro)
                .labelValues(servicio);
    }

    /** sumar cuenta una orden publicada */
    public void sumar() {
        serie.inc();
    }

    /** valor devuelve el total acumulado */
    public double valor() {
        return serie.get();
    }
}
