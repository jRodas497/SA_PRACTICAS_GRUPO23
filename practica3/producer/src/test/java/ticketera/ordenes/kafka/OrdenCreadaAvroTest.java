package ticketera.ordenes.kafka;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V1;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V2;

import java.io.IOException;

import org.apache.avro.generic.GenericRecord;
import org.junit.jupiter.api.Test;

// El mapeo Java produce exactamente los bytes de los fixtures que también usa el consumidor Go
class OrdenCreadaAvroTest {

    @Test
    void eventoV1CodificaALosBytesDelFixture() throws IOException {
        GenericRecord registro = OrdenCreadaAvro.aRegistro(ORDEN_V1, 1);

        assertThat(registro.getSchema()).isEqualTo(OrdenCreadaAvro.esquema(1));
        assertThat(FixturesOrden.binario(registro)).isEqualTo(FixturesOrden.cuerpo("orden-creada-v1.bin"));
    }

    @Test
    void eventoV2ConMetodoPagoCodificaALosBytesDelFixture() throws IOException {
        GenericRecord registro = OrdenCreadaAvro.aRegistro(ORDEN_V2, 2);

        assertThat(registro.getSchema()).isEqualTo(OrdenCreadaAvro.esquema(2));
        assertThat(FixturesOrden.binario(registro)).isEqualTo(FixturesOrden.cuerpo("orden-creada-v2.bin"));
    }

    // Con v1 el campo no existe en el esquema: el método de pago se descarta y no rompe la escritura
    @Test
    void conV1ElMetodoPagoSeDescarta() {
        GenericRecord registro = OrdenCreadaAvro.aRegistro(ORDEN_V2, 1);

        assertThat(registro.getSchema().getField("metodoPago")).isNull();
        assertThat(registro.get("ordenId")).isEqualTo(ORDEN_V2.ordenId());
    }

    @Test
    void conV2SinMetodoPagoElCampoQuedaNulo() {
        assertThat(OrdenCreadaAvro.aRegistro(ORDEN_V1, 2).get("metodoPago")).isNull();
    }

    @Test
    void soloExistenLasVersiones1Y2() {
        assertThatThrownBy(() -> OrdenCreadaAvro.esquema(3))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("1 o 2");
    }
}
