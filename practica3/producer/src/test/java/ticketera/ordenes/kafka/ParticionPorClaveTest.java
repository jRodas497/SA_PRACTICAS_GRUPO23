package ticketera.ordenes.kafka;

import static org.assertj.core.api.Assertions.assertThat;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V1;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V2;

import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.IntStream;

import org.apache.kafka.clients.producer.MockProducer;
import org.apache.kafka.clients.producer.Partitioner;
import org.apache.kafka.clients.producer.internals.BuiltInPartitioner;
import org.apache.kafka.common.Cluster;
import org.apache.kafka.common.Node;
import org.apache.kafka.common.PartitionInfo;
import org.apache.kafka.common.serialization.StringSerializer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

// Partición que elige el particionador por defecto de Kafka (murmur2 de la clave, módulo el número de
// particiones) para las órdenes de los fixtures. Son los números que cita docs/particionamiento.md
class ParticionPorClaveTest {

    // Sin partitioner.class, KafkaProducer manda los registros con clave a partitionForKey. MockProducer sin
    // particionador usa siempre la partición 0, por eso se le pasa el mismo cálculo
    private static final Partitioner COMO_EL_PRODUCTOR = new Partitioner() {
        @Override
        public int partition(String topico, Object clave, byte[] bytesClave, Object valor, byte[] bytesValor,
                Cluster cluster) {
            return BuiltInPartitioner.partitionForKey(bytesClave, cluster.partitionsForTopic(topico).size());
        }

        @Override
        public void configure(Map<String, ?> configuracion) {
        }

        @Override
        public void close() {
        }
    };

    private static final String TOPICO = "ordenes.creadas";
    private static final Duration ESPERA = Duration.ofSeconds(5);
    private static final Node BROKER = new Node(0, "broker", 9092);

    private final RegistryEnMemoria registry = new RegistryEnMemoria();

    @BeforeEach
    void registrarV1() throws Exception {
        registry.registrar(1);
    }

    @AfterEach
    void limpiar() {
        registry.close();
    }

    // Las dos órdenes son del mismo evento: si la clave fuera eventoId caerían juntas
    @Test
    void conTresParticionesCadaOrdenCaeEnLaQueDictaSuOrdenId() {
        PublicadorKafka publicador = publicador(3);

        assertThat(publicador.publicar(ORDEN_V1).particion()).isEqualTo(1);
        assertThat(publicador.publicar(ORDEN_V2).particion()).isEqualTo(0);
    }

    @Test
    void laMismaOrdenCaeSiempreEnLaMismaParticion() {
        PublicadorKafka publicador = publicador(3);

        Set<Integer> particiones = Set.copyOf(IntStream.range(0, 5)
                .mapToObj(i -> publicador.publicar(ORDEN_V1).particion()).toList());

        assertThat(particiones).containsExactly(1);
    }

    // Agregar particiones cambia el resultado del módulo: los eventos nuevos de una orden pueden ir a otra
    // partición que los viejos, y entre ellas Kafka no guarda orden
    @Test
    void conSeisParticionesLaSegundaOrdenCambiaDeParticion() {
        assertThat(publicador(6).publicar(ORDEN_V1).particion()).isEqualTo(1);
        assertThat(publicador(6).publicar(ORDEN_V2).particion()).isEqualTo(3);
    }

    private PublicadorKafka publicador(int particiones) {
        List<PartitionInfo> info = IntStream.range(0, particiones)
                .mapToObj(p -> new PartitionInfo(TOPICO, p, BROKER, new Node[] {BROKER}, new Node[] {BROKER}))
                .toList();
        Cluster cluster = new Cluster("ticketera", List.of(BROKER), info, Set.of(), Set.of());
        MockProducer<String, Object> productor =
                new MockProducer<>(cluster, true, COMO_EL_PRODUCTOR, new StringSerializer(), registry.cable());
        return new PublicadorKafka(productor, TOPICO, 1, ESPERA);
    }
}
