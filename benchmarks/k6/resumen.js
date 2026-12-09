// Resumen de una corrida de k6: convierte las métricas del final de la prueba en un JSON estable
// y en unas líneas legibles para la consola. scripts/summarize.py lee la clave metrics (formato
// estándar de k6: metrics.<nombre>.values); los campos en español son las definiciones de abajo.
//
// Definiciones:
//   solicitudes = llamadas hechas (con respuesta o con excepción del cliente)
//   intentos    = solicitudes + fallos de conexión (iteraciones que no llegaron a llamar)
//   errores     = intentos que no terminaron en OK con la respuesta esperada
//   rps         = solicitudes / duración real; iteraciones/s se reporta aparte

// contexto: { fase, rpc, metodo, target, vusObjetivo, conMeseta, tramos: [etiquetas], parametros }
export function crearResumen(data, contexto) {
  const m = data.metrics;
  const v = (nombre) => (m[nombre] ? m[nombre].values : {});
  const duracion = data.state.testRunDurationMs / 1000;
  const codigos = {};
  for (const [clave, metrica] of Object.entries(m)) {
    const r = /^grpc_respuestas\{codigo:(.+)\}$/.exec(clave);
    if (r && metrica.values.count > 0) codigos[r[1]] = metrica.values.count;
  }
  const excepciones = v('grpc_excepciones').count || 0;
  const fallosConexion = v('grpc_fallos_conexion').count || 0;
  const solicitudes = (v('grpc_respuestas').count || 0) + excepciones;
  const intentos = solicitudes + fallosConexion;
  const ok = codigos.OK || 0;
  const porTramo = {};
  for (const tramo of contexto.tramos) {
    const x = v(`grpc_req_duration{tramo_vus:${tramo}}`);
    if (x.count > 0) porTramo[tramo] = latencias(x);
  }
  const vistos = v('vus_activos_vistos').max || 0;
  return {
    herramienta: 'k6', escenario: 'venta-flash',
    fase: contexto.fase, rpc: contexto.rpc, metodo: contexto.metodo, target: contexto.target,
    parametros: contexto.parametros,
    duracion_real_s: duracion,
    vus: { objetivo: contexto.vusObjetivo, max_activos_vistos: vistos, alcanzo_objetivo: vistos >= contexto.vusObjetivo,
      con_meseta: contexto.conMeseta },
    intentos, solicitudes, ok, errores: intentos - ok,
    tasa_errores: intentos > 0 ? (intentos - ok) / intentos : null,
    rps: solicitudes / duracion, rps_ok: ok / duracion,
    iteraciones: v('iterations').count || 0, iteraciones_por_s: v('iterations').rate || 0,
    codigos, excepciones, fallos_conexion: fallosConexion,
    respuestas_validadas: v('grpc_validadas').count || 0,
    latencia_ms: latencias(v('grpc_req_duration')),
    latencia_ms_por_tramo_vus: porTramo,
    metrics: m,
  };
}

export function textoResumen(r) {
  const f = (n) => (n === undefined || n === null ? '-' : Number(n).toFixed(2));
  const tramos = Object.entries(r.latencia_ms_por_tramo_vus).map(([k, x]) => `${k}: ${f(x.p95)}`).join(' | ');
  const aviso = r.vus.alcanzo_objetivo || r.fase !== 'medicion' ? ''
    : `  AVISO: no alcanzó MAX_VUS${r.vus.con_meseta ? '' : ' (sin meseta el último VU puede no llamar)'}`;
  const fallos = r.fallos_conexion || r.excepciones
    ? ` | fallos de conexión ${r.fallos_conexion}, excepciones ${r.excepciones}` : '';
  return [
    `[k6] ${r.fase} ${r.rpc} -> ${r.target} | ${f(r.duracion_real_s)} s | VUs ${r.vus.max_activos_vistos}/${r.vus.objetivo}${aviso}`,
    `[k6] solicitudes ${r.solicitudes} (${f(r.rps)}/s) | iteraciones/s ${f(r.iteraciones_por_s)} | ` +
      `errores ${r.errores} de ${r.intentos} (${f((r.tasa_errores || 0) * 100)} %) | códigos ${JSON.stringify(r.codigos)}${fallos}`,
    `[k6] latencia ms p50 ${f(r.latencia_ms.p50)} | p95 ${f(r.latencia_ms.p95)} | p99 ${f(r.latencia_ms.p99)} | max ${f(r.latencia_ms.max)}`,
    `[k6] p95 por tramo de VUs: ${tramos} | contenido validado en ${r.respuestas_validadas} respuestas`,
    '',
  ].join('\n');
}

function latencias(x) {
  if (!x.count) return { p50: null, p95: null, p99: null, min: null, avg: null, max: null, n: 0 };
  return { p50: x['p(50)'], p95: x['p(95)'], p99: x['p(99)'], min: x.min, avg: x.avg, max: x.max, n: x.count };
}
