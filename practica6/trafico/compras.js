// Compras de prueba contra Órdenes por gRPC, a ritmo constante, recorriendo en orden los asientos de Inventario.
// Lo corre scripts/generar-trafico.sh en un Job del clúster; ese script arma el ConfigMap con este archivo,
// servicios/ordenes/proto/orden.proto y servicios/inventario/fixtures/asientos.csv
import grpc from 'k6/net/grpc';
import { check } from 'k6';
import exec from 'k6/execution';
import { SharedArray } from 'k6/data';

// TASA son las compras por segundo; acepta decimales, como 0.5
const TASA = Number(__ENV.TASA || '1');

// DURACION es cuánto dura la corrida, en el formato de k6 (30s, 30m, 2h)
const DURACION = __ENV.DURACION || '30m';

// ORDENES es la dirección gRPC de Órdenes
const ORDENES = __ENV.ORDENES_ADDR || 'ordenes.ticketera:50051';

// COMPRADOR es el x-comprador-id de todas las compras
const COMPRADOR = __ENV.COMPRADOR || 'comprador-k6';

// ASIENTOS son las filas evento_id,asiento_id del CSV de Inventario, compartidas entre los VU
const ASIENTOS = new SharedArray('asientos', function leerAsientos() {
  return open(__ENV.ASIENTOS || './asientos.csv')
    .split('\n')
    .slice(1)
    .map((linea) => linea.trim())
    .filter((linea) => linea !== '')
    .map((linea) => {
      const [eventoId, asientoId] = linea.split(',');
      return { eventoId, asientoId };
    });
});

// cliente es el cliente gRPC de cada VU, con orden.proto cargado en el contexto de inicio
const cliente = new grpc.Client();
cliente.load([__ENV.PROTO_DIR || '.'], 'orden.proto');

// conectado indica si el VU ya abrió su conexión
let conectado = false;

// options reparte las compras de manera uniforme: TASA por segundo, expresada por minuto para admitir decimales
export const options = {
  scenarios: {
    compras: {
      executor: 'constant-arrival-rate',
      rate: Math.max(1, Math.round(TASA * 60)),
      timeUnit: '1m',
      duration: DURACION,
      preAllocatedVUs: Math.max(2, Math.ceil(TASA * 2)),
      maxVUs: Math.max(20, Math.ceil(TASA * 20)),
    },
  },
  summaryTrendStats: ['avg', 'p(50)', 'p(95)', 'p(99)', 'max'],
};

// setup elige la corrida y el primer asiento: el desplazamiento avanza con la hora al mismo ritmo que las compras,
// así una corrida nueva no repite los asientos que la anterior todavía tiene reservados
export function setup() {
  const ahora = Date.now();
  return {
    corrida: ahora.toString(36),
    desplazamiento: Math.floor((ahora / 1000) * TASA) % ASIENTOS.length,
  };
}

// comprar hace una compra con una idempotency_key nueva sobre el siguiente asiento de la lista
export default function comprar(datos) {
  if (!conectado) {
    cliente.connect(ORDENES, { plaintext: true, timeout: '10s' });
    conectado = true;
  }
  const numero = exec.scenario.iterationInTest;
  const asiento = ASIENTOS[(datos.desplazamiento + numero) % ASIENTOS.length];
  const respuesta = cliente.invoke(
    'ticketera.v1.OrdenesService/CrearOrden',
    {
      evento_id: asiento.eventoId,
      asiento: asiento.asientoId,
      monto: 35000,
      moneda: 'GTQ',
      idempotency_key: `k6-${datos.corrida}-${String(numero).padStart(7, '0')}`,
    },
    { metadata: { 'x-comprador-id': COMPRADOR }, timeout: '20s' },
  );
  check(respuesta, {
    'CrearOrden responde OK': (r) => r && r.status === grpc.StatusOK,
  });
}
