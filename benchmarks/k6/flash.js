// Escenario "venta flash" con k6 gRPC: rampa de 0 a MAX_VUS usuarios virtuales (VUs).
// Cada VU abre una conexión y la reutiliza; cada iteración hace exactamente una llamada,
// así que solicitudes/s e iteraciones/s solo difieren si falla la conexión (ambas se registran).
// Se configura con variables de entorno (ver README.md); no se edita entre lenguajes.
import grpc from 'k6/net/grpc';
import exec from 'k6/execution';
import { check, sleep } from 'k6';
import { SharedArray } from 'k6/data';
import { Counter, Gauge } from 'k6/metrics';
import { crearResumen, textoResumen } from './resumen.js';

const RPCS = {
  obtener: 'ticketera.v1.EventoService/ObtenerEvento',
  listar: 'ticketera.v1.EventoService/ListarEventos',
};
const RPC = __ENV.RPC || 'obtener';
if (!RPCS[RPC]) throw new Error(`RPC inválido "${RPC}": usar obtener o listar`);
const METODO = RPCS[RPC];
const TARGET = __ENV.TARGET || 'eventos:50051';
const FASE = __ENV.FASE || 'medicion';
const MAX_VUS = entero('MAX_VUS', 500, 1);
const RAMP_S = entero('RAMP_S', 60, 1);
// Meseta opcional en MAX_VUS. Por defecto 0: rampa sola, como propone el ADR 0003. Sin meseta, el
// último VU se activa en el instante final y puede no llegar a llamar (por eso es solo un aviso).
const MESETA_S = entero('MESETA_S', 0, 0);
const TIMEOUT_S = entero('TIMEOUT_S', 5, 1);
const PAUSA_MS = entero('PAUSA_MS', 0, 0);
// Convertir la respuesta a objetos JS triplica el CPU de k6 (medido con listar) y le resta RPS al
// servicio. El código gRPC se revisa siempre; el contenido, en la primera llamada de cada VU y en
// 1 de cada VALIDAR_CADA. VALIDAR_CADA=1 valida todas.
const VALIDAR_CADA = entero('VALIDAR_CADA', 1000, 1);
const PAYLOAD = __ENV.PAYLOAD || `/payloads/${RPC}.json`;
const RESUMEN = __ENV.RESUMEN || '/out/k6-summary.json';

// Mismo archivo que ghz: un arreglo se recorre en orden circular (round-robin), igual que ghz -D.
const mensajes = new SharedArray('mensajes', () => {
  const datos = JSON.parse(open(PAYLOAD));
  return Array.isArray(datos) ? datos : [datos];
});

const cliente = new grpc.Client();
cliente.load([__ENV.PROTO_DIR || '/proto'], 'evento.proto');

// Nombres de los códigos gRPC; el índice es el número del código.
const CODIGOS = ['OK', 'CANCELLED', 'UNKNOWN', 'INVALID_ARGUMENT', 'DEADLINE_EXCEEDED', 'NOT_FOUND',
  'ALREADY_EXISTS', 'PERMISSION_DENIED', 'RESOURCE_EXHAUSTED', 'FAILED_PRECONDITION', 'ABORTED',
  'OUT_OF_RANGE', 'UNIMPLEMENTED', 'INTERNAL', 'UNAVAILABLE', 'DATA_LOSS', 'UNAUTHENTICATED'];

const respuestas = new Counter('grpc_respuestas'); // por código gRPC (tag codigo)
const excepciones = new Counter('grpc_excepciones'); // la llamada lanzó excepción en el cliente
const fallosConexion = new Counter('grpc_fallos_conexion'); // el VU no pudo conectar: no hubo llamada
const vusVistos = new Gauge('vus_activos_vistos'); // VUs activos vistos desde las iteraciones
const validadas = new Counter('grpc_validadas'); // respuestas OK cuyo contenido se revisó

// Latencia por tramo de VUs activos (5 tramos), para ver cómo cambia al subir la carga.
const TRAMOS = 5;
const ANCHO = Math.ceil(MAX_VUS / TRAMOS);
const etiqueta = (t) => `${(t - 1) * ANCHO + 1}-${Math.min(t * ANCHO, MAX_VUS)}`;
const tramo = (vus) => etiqueta(Math.min(TRAMOS, Math.max(1, Math.ceil(vus / ANCHO))));

// k6 solo muestra submétricas (por tag) en el resumen si tienen un umbral; estos siempre se cumplen.
// Único umbral real, solo en la fase medida y con meseta: haber visto MAX_VUS VUs activos (si no, k6
// sale con 99). Sin meseta llegar al último VU depende del azar y queda como aviso en el resumen.
const umbrales = FASE === 'medicion' && MESETA_S > 0 ? { vus_activos_vistos: [`value>=${MAX_VUS}`] } : {};
for (const c of [...CODIGOS, 'RESPUESTA_INVALIDA']) umbrales[`grpc_respuestas{codigo:${c}}`] = ['count>=0'];
for (let t = 1; t <= TRAMOS; t++) umbrales[`grpc_req_duration{tramo_vus:${etiqueta(t)}}`] = ['max>=0'];

const etapas = [{ duration: `${RAMP_S}s`, target: MAX_VUS }];
if (MESETA_S > 0) etapas.push({ duration: `${MESETA_S}s`, target: MAX_VUS });

export const options = {
  scenarios: {
    [FASE]: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: etapas,
      gracefulRampDown: `${TIMEOUT_S}s`,
      gracefulStop: `${TIMEOUT_S}s`,
    },
  },
  systemTags: ['status'], // CSV crudo compacto: solo el código gRPC de cada solicitud
  summaryTrendStats: ['min', 'avg', 'p(50)', 'p(95)', 'p(99)', 'max', 'count'],
  thresholds: umbrales,
};

let conectado = false; // por VU: el módulo se evalúa una vez por cada VU
let maxVisto = 0;
let llamadas = 0;

export default function () {
  const vus = exec.instance.vusActive;
  if (vus > maxVisto) {
    maxVisto = vus;
    vusVistos.add(vus);
  }
  const tags = { tramo_vus: tramo(vus) };
  if (!conectado) {
    try {
      cliente.connect(TARGET, { plaintext: true, timeout: `${TIMEOUT_S}s` });
      conectado = true;
    } catch (e) {
      fallosConexion.add(1, tags);
      exito(false, tags);
      sleep(1); // sin servidor, reintentar sin pausa solo gasta CPU del generador
      return;
    }
  }
  const i = exec.scenario.iterationInTest;
  const datos = mensajes[i % mensajes.length];
  const validar = llamadas++ === 0 || i % VALIDAR_CADA === 0;
  let res;
  try {
    res = cliente.invoke(METODO, datos, { timeout: `${TIMEOUT_S}s`, tags, discardResponseMessage: !validar });
  } catch (e) {
    excepciones.add(1, tags);
    exito(false, tags);
    return;
  }
  // res.status es un objeto de Go: Number() da el código y String() su nombre en inglés.
  const numero = Number(res.status);
  let codigo = CODIGOS[numero] || `CODIGO_${numero}`;
  if (numero === 0 && validar) {
    validadas.add(1);
    if (!esperada(datos, res.message)) codigo = 'RESPUESTA_INVALIDA';
  }
  respuestas.add(1, { codigo, ...tags });
  exito(codigo === 'OK', tags);
  if (PAUSA_MS > 0) sleep(PAUSA_MS / 1000);
}

// Un check por intento: la métrica estándar checks da la tasa de éxito que lee scripts/summarize.py.
function exito(bien, tags) {
  check(null, { 'OK con la respuesta esperada': () => bien }, tags);
}

// Un OK con contenido equivocado también es error: el estado no basta.
function esperada(datos, mensaje) {
  if (RPC === 'obtener') return mensaje && mensaje.id === datos.id;
  return mensaje && Array.isArray(mensaje.eventos) && mensaje.eventos.length === 50;
}

export function handleSummary(data) {
  const resumen = crearResumen(data, {
    fase: FASE, rpc: RPC, metodo: METODO, target: TARGET, vusObjetivo: MAX_VUS, conMeseta: MESETA_S > 0,
    tramos: Array.from({ length: TRAMOS }, (_, k) => etiqueta(k + 1)),
    parametros: { max_vus: MAX_VUS, ramp_s: RAMP_S, meseta_s: MESETA_S, timeout_s: TIMEOUT_S, pausa_ms: PAUSA_MS,
      validar_cada: VALIDAR_CADA, payload: PAYLOAD, mensajes_distintos: mensajes.length,
      conexion: 'una por VU, reutilizada' },
  });
  return { [RESUMEN]: JSON.stringify(resumen, null, 2), stdout: textoResumen(resumen) };
}

function entero(nombre, defecto, minimo) {
  const crudo = __ENV[nombre];
  const valor = crudo === undefined || crudo === '' ? defecto : Number(crudo);
  if (!Number.isInteger(valor) || valor < minimo) throw new Error(`${nombre} debe ser un entero >= ${minimo}`);
  return valor;
}
