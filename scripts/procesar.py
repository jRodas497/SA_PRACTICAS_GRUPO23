#!/usr/bin/env python3
"""Procesa una bateria de corridas y escribe los datos para tablas y graficas. Solo biblioteca estandar.

  python3 scripts/procesar.py [--raiz results/raw] [--salida results/processed]

Lee <raiz>/<lenguaje>/<rpc>/<escenario>/run-*/ sin modificar nada y escribe en --salida:
  corridas.csv  una fila por corrida, tambien las fallidas, omitidas o no validas (con el motivo)
  agregado.csv  por lenguaje, rpc, escenario y metrica: n, mediana, minimo, maximo y valor de cada corrida
  tablas.md     las mismas cifras en tablas Markdown, con las condiciones de prueba
  condiciones.json  maquina, limites y parametros de carga tomados de los manifiestos (para las graficas)
  tramos.csv    venta flash: latencia por tramo de VUs de cada corrida valida (de k6-summary.json)
Una corrida es valida si su estado es OK y su crudo de carga (ghz.json[.gz] o k6-summary.json) se puede leer.
Nada se imputa: lo que falta queda vacio y se lista en la columna faltantes.
"""
import argparse, csv, gzip, json, re, statistics
from pathlib import Path

LENGUAJES = ["go", "rust", "dotnet", "java"]
NOMBRES = {"go": "Go", "rust": "Rust", "dotnet": ".NET", "java": "Java"}
GENERADOR = {"ghz": "ticketera-loadgen", "k6": "ticketera-k6"}
ESCENARIOS = {"constant": "carga constante (ghz)", "flash": "venta flash (k6)"}
# ghz con -z corta las solicitudes en vuelo al terminar la ventana; no son fallas del servicio
FIN_VENTANA = re.compile(r"use of closed network connection|context canceled|code = Canceled")
UMBRAL = 0.9   # fraccion del limite de CPU desde la que se marca saturacion o limite alcanzado

# metrica, unidad, por grupo (True) o por lenguaje con todas sus corridas (False)
METRICAS = [("p50_ms", "ms", True), ("p95_ms", "ms", True), ("p99_ms", "ms", True),
            ("rps_ok", "solicitudes/s", True), ("rps_total", "solicitudes/s", True),
            ("tasa_errores_pct", "%", True), ("carga_cpu_pct", "% de 1 vCPU", True),
            ("carga_mem_mib", "MiB", True), ("carga_mem_max_mib", "MiB", True), ("generador_cpu_pct", "%", True),
            ("arranque_s", "s", False), ("reposo_cpu_pct", "% de 1 vCPU", False),
            ("reposo_mem_mib", "MiB", False), ("imagen_mib", "MiB", False)]
COLUMNAS = ["run_id", "lenguaje", "rpc", "escenario", "rep", "intento", "modo", "estado", "valida", "motivo",
            "herramienta", "duracion_s", "solicitudes", "ok", "errores", "denominador_errores", "tasa_errores_pct",
            "errores_fin_ventana", "codigos", "rps_total", "rps_ok", "p50_ms", "p95_ms", "p99_ms", "arranque_s",
            "imagen_mib", "reposo_cpu_pct", "reposo_mem_mib", "carga_cpu_pct", "carga_cpu_max_pct", "carga_mem_mib",
            "carga_mem_max_mib", "carga_cpu_limitado_pct", "muestras_carga", "hueco_max_s", "generador",
            "generador_cpus", "generador_cpu_pct", "generador_saturado", "vus_max", "avisos", "faltantes", "dir"]


def leer(p):
    """Lee un JSON; si no existe p pero si p.gz (crudos de ghz comprimidos), lee el comprimido."""
    gz = p.with_name(p.name + ".gz")
    if not p.exists() and gz.exists():
        with gzip.open(gz, "rt", encoding="utf-8") as f:
            return json.load(f)
    return json.loads(p.read_text())


def hay_ghz(d):
    return (d / "ghz.json").exists() or (d / "ghz.json.gz").exists()


def env(p):
    return dict(l.split("=", 1) for l in p.read_text().splitlines() if "=" in l) if p.exists() else {}


def carga_ghz(d):
    g = leer(d / "ghz.json")
    lat = {x["percentage"]: x["latency"] / 1e6 for x in g.get("latencyDistribution") or []}
    errs = g.get("errorDistribution") or {}
    fin = sum(n for msg, n in errs.items() if FIN_VENTANA.search(msg)) if g.get("endReason") == "timeout" else 0
    return {"herramienta": "ghz", "duracion_s": g["total"] / 1e9, "solicitudes": g["count"],
            "ok": (g.get("statusCodeDistribution") or {}).get("OK", 0), "denominador_errores": g["count"],
            "codigos": g.get("statusCodeDistribution") or {}, "errores_fin_ventana": fin,
            "p50_ms": lat.get(50), "p95_ms": lat.get(95), "p99_ms": lat.get(99)}


def carga_k6(d):
    k = leer(d / "k6-summary.json")
    lat = k.get("latencia_ms") or {}
    gen = leer(d / "k6-generador.json") if (d / "k6-generador.json").exists() else {}
    return {"herramienta": "k6", "duracion_s": k["duracion_real_s"], "solicitudes": k["solicitudes"], "ok": k["ok"],
            "denominador_errores": k["intentos"], "codigos": k.get("codigos") or {}, "errores_fin_ventana": 0,
            "p50_ms": lat.get("p50"), "p95_ms": lat.get("p95"), "p99_ms": lat.get("p99"),
            "vus_max": (k.get("vus") or {}).get("max_activos_vistos"), "_vus_objetivo": (k.get("vus") or {}).get("objetivo"),
            "_k6_saturado": gen.get("saturado")}


def fase(res, ctr, nombre, metrica, est="media"):
    x = ((res.get("contenedores") or {}).get(ctr) or {}).get(nombre, {}).get(metrica)
    return x.get(est) if isinstance(x, dict) else x


def corrida(d, raiz):
    partes = d.relative_to(raiz).parts
    f = {"lenguaje": partes[0], "rpc": partes[1], "escenario": partes[2], "intento": d.name, "dir": ruta_visible(d),
         "_ruta": d, "valida": "no"}
    try:
        m = leer(d / "manifest.json")
    except (OSError, ValueError) as e:
        return {**f, "motivo": f"manifest.json ilegible: {e}"}, None
    f.update(run_id=m["run_id"], rep=m["rep"], modo=m["mode"], estado=m["status"], arranque_s=m.get("startup_to_serving_s"))
    if m["status"] != "OK":
        return {**f, "motivo": f"estado {m['status']}: {m.get('reason') or 'sin motivo'}"}, m
    try:
        c = carga_ghz(d) if hay_ghz(d) else carga_k6(d)
    except (OSError, EOFError, ValueError, KeyError, TypeError, ZeroDivisionError) as e:
        return {**f, "motivo": f"crudo de carga ilegible o ausente: {e}"}, m
    k6_sat, vus_obj = c.pop("_k6_saturado", None), c.pop("_vus_objetivo", None)
    f.update(c, valida="si", motivo="", codigos=json.dumps(c["codigos"], sort_keys=True))
    f["errores"] = c["denominador_errores"] - c["ok"]
    f["tasa_errores_pct"] = 100 * f["errores"] / c["denominador_errores"] if c["denominador_errores"] else None
    f["rps_total"], f["rps_ok"] = c["solicitudes"] / c["duracion_s"], c["ok"] / c["duracion_s"]
    faltan, avisos = [], []
    try:
        im = leer(d / "image.json")
        f["imagen_mib"] = im.get("sin_comprimir_mib")
        if f["imagen_mib"] is None: faltan.append("image.json: " + im.get("error", "sin tamaño"))
    except (OSError, ValueError):
        faltan.append("image.json")
    try:
        res = leer(d / "resources.json")
    except (OSError, ValueError):
        res = {}; faltan.append("resources.json")
    svc, gen = f"ticketera-{m['lang']}", GENERADOR[c["herramienta"]]
    f.update(reposo_cpu_pct=fase(res, svc, "reposo", "cpu_pct"), reposo_mem_mib=fase(res, svc, "reposo", "mem_mib"),
             carga_cpu_pct=fase(res, svc, "medicion", "cpu_pct"), carga_cpu_max_pct=fase(res, svc, "medicion", "cpu_pct", "max"),
             carga_mem_mib=fase(res, svc, "medicion", "mem_mib"), carga_mem_max_mib=fase(res, svc, "medicion", "mem_mib", "max"),
             carga_cpu_limitado_pct=fase(res, svc, "medicion", "limitado_pct"),
             muestras_carga=fase(res, svc, "medicion", "muestras"), hueco_max_s=fase(res, svc, "medicion", "hueco_max_s"),
             generador=gen, generador_cpu_pct=fase(res, gen, "medicion", "cpu_pct"))
    f["generador_cpus"] = float(env(d / "k6-params.env").get("LOADGEN_CPUS") or m["loadgen"]["cpus"]) \
        if c["herramienta"] == "k6" else float(m["loadgen"]["cpus"])
    for k in ("reposo_cpu_pct", "carga_cpu_pct", "generador_cpu_pct"):
        if f[k] is None and res: faltan.append(f"{k} (sin muestras)")
    sat = k6_sat or (f["generador_cpu_pct"] is not None and f["generador_cpu_pct"] >= UMBRAL * 100 * f["generador_cpus"])
    f["generador_saturado"] = "si" if sat else "no"
    if sat: avisos.append("generador saturado")
    if (f["carga_cpu_pct"] or 0) >= UMBRAL * 100: avisos.append("servicio al límite de CPU")
    if (f["carga_mem_max_mib"] or 0) >= UMBRAL * m["limits"]["memory_bytes"] / 2**20: avisos.append("memoria cerca del límite")
    if (f["hueco_max_s"] or 0) > 2.5: avisos.append(f"hueco de {f['hueco_max_s']} s en stats.csv")
    if f["errores_fin_ventana"]: avisos.append(f"{f['errores_fin_ventana']} errores de fin de ventana (ghz -z)")
    if vus_obj and (f.get("vus_max") or 0) < vus_obj - 1:   # sin meseta, el ultimo VU puede no llegar a llamar
        avisos.append(f"k6 llegó a {f['vus_max']} de {vus_obj} VUs")
    f["avisos"], f["faltantes"] = "; ".join(avisos), "; ".join(faltan)
    return f, m


def numero(v, unidad):
    if v is None or v == "": return "-"
    if unidad == "solicitudes/s": return f"{v:,.0f}".replace(",", " ")
    if unidad == "ms": return f"{v:.2f}" if v < 10 else f"{v:.1f}"
    if unidad.startswith("%"): return f"{v:.2f}" if v < 1 else f"{v:.1f}"
    return f"{v:.2f}" if unidad == "s" else f"{v:.1f}"


def celda(a, unidad):
    if not a: return "-"
    if a["n"] == 1: return numero(a["mediana"], unidad)
    return f"{numero(a['mediana'], unidad)} [{numero(a['min'], unidad)}–{numero(a['max'], unidad)}]"


def ruta_visible(p):
    """Ruta desde la ultima carpeta results/ (o relativa al directorio actual): no publica rutas locales."""
    r = Path(p).resolve()
    if "results" in r.parts:
        return "/".join(r.parts[len(r.parts) - 1 - r.parts[::-1].index("results"):])
    return str(r.relative_to(Path.cwd())) if r.is_relative_to(Path.cwd()) else r.name


def condiciones(mans, filas, raiz):
    """Condiciones de prueba tomadas de los manifiestos; si difieren entre corridas se listan todos los valores."""
    uno = lambda k: ", ".join(sorted({str(k(m)) for m in mans})) or "-"
    p = lambda k: uno(lambda m: m["params"][k])
    gen = ", ".join(sorted({f"{f['generador_cpus']:g}" for f in filas if f.get("generador_cpus")})) or "-"
    return {"fuente": ruta_visible(raiz), "modo": uno(lambda m: m["mode"]), "commit": uno(lambda m: m["git_commit"]),
            "maquina": f"{uno(lambda m: m['host_cpu_model'])}, {uno(lambda m: m['host_cpus'])} CPU, "
                       f"{uno(lambda m: m['host_mem_mb'])} MB, kernel {uno(lambda m: m['host_kernel'])}, "
                       f"Docker {uno(lambda m: m['docker_version'])}",
            "servicio": f"{uno(lambda m: f'{m["limits"]["nano_cpus"] / 1e9:g}')} vCPU y "
                        f"{uno(lambda m: m['limits']['memory_bytes'] // 2**20)} MiB sin swap, arranque en frío en cada corrida",
            "constante": f"ghz, {p('concurrency')} solicitudes concurrentes en {p('connections')} conexiones, "
                         f"{p('duration_s')} s de medición tras {p('warmup_s')} s de calentamiento",
            "flash": f"k6, rampa de 0 a 500 VUs en {p('ramp_s')} s tras {p('warmup_s')} s de calentamiento",
            "reposo_s": p("idle_s"), "generador": f"{gen} CPU, en la misma máquina",
            "corridas": len(filas), "validas": sum(f["valida"] == "si" for f in filas)}


def tramos(filas):
    out = []
    for f in filas:
        if f["valida"] != "si" or f.get("herramienta") != "k6": continue
        k = leer(f["_ruta"] / "k6-summary.json")
        for t, x in (k.get("latencia_ms_por_tramo_vus") or {}).items():
            out.append({"lenguaje": f["lenguaje"], "rpc": f["rpc"], "rep": f["rep"], "tramo_vus": t,
                        "inicio_vus": int(t.split("-")[0]), "solicitudes": x["n"], "p50_ms": x["p50"],
                        "p95_ms": x["p95"], "p99_ms": x["p99"]})
    return sorted(out, key=lambda r: (LENGUAJES.index(r["lenguaje"]), r["rpc"], r["inicio_vus"], r["rep"]))


def tabla_tramos(tr):
    out = []
    for rpc in ("obtener", "listar"):
        filas = [r for r in tr if r["rpc"] == rpc]
        cortes = sorted({(r["inicio_vus"], r["tramo_vus"]) for r in filas})
        if not cortes: continue
        out += [f"## Venta flash, {rpc}: p95 por tramo de VUs (ms)", "",
                "| Lenguaje | " + " | ".join(t for _, t in cortes) + " |", "|---|" + "---:|" * len(cortes)]
        for l in LENGUAJES:
            v = [[r["p95_ms"] for r in filas if r["lenguaje"] == l and r["tramo_vus"] == t] for _, t in cortes]
            if any(v):
                out.append(f"| {NOMBRES[l]} | " + " | ".join(numero(statistics.median(x), "ms") if x else "-" for x in v) + " |")
        out += ["", "Mediana entre corridas del p95 de cada tramo (las solicitudes hechas mientras había esa cantidad de VUs).", ""]
    return out


def tablas(filas, agr, cond, tr=()):
    a = lambda l, r, e, met: agr.get((l, r, e, met))
    out = ["# Resultados procesados", "", "Generado por `scripts/procesar.py`; no editar a mano.", "",
           f"- Fuente: `{cond['fuente']}` (modo: {cond['modo']}; commit {cond['commit']}).",
           f"- Máquina: {cond['maquina']}.", f"- Servicio: {cond['servicio']}.",
           f"- Carga constante: {cond['constante']}. Venta flash: {cond['flash']}. Reposo: {cond['reposo_s']} s.",
           f"- Generador de carga: {cond['generador']}.",
           f"- Corridas: {cond['corridas']} ({cond['validas']} válidas). Celdas: mediana [mínimo–máximo] de las "
           "corridas válidas; n = corridas.",
           "- RPS exitoso = solicitudes OK / duración de la medición. Errores % = (denominador − OK) / denominador; "
           "el denominador son las solicitudes terminadas en la ventana (ghz) o los intentos (k6, incluye fallos de "
           "conexión). Los errores de fin de ventana de ghz se cuentan y se listan en los avisos.", ""]
    cols = [("p50_ms", "p50 ms"), ("p95_ms", "p95 ms"), ("p99_ms", "p99 ms"), ("rps_ok", "RPS exitoso"),
            ("rps_total", "RPS total"), ("tasa_errores_pct", "Errores %"), ("carga_cpu_pct", "CPU carga %"),
            ("carga_mem_mib", "Mem. carga MiB"), ("generador_cpu_pct", "CPU generador %")]
    unidad = {k: u for k, u, _ in METRICAS}
    for rpc in ("obtener", "listar"):
        for esc in ESCENARIOS:
            ls = [l for l in LENGUAJES if a(l, rpc, esc, "p50_ms")]
            if not ls: continue
            out += [f"## {rpc} · {ESCENARIOS[esc]}", "", "| Lenguaje | n | " + " | ".join(t for _, t in cols) + " |",
                    "|---|---:|" + "---:|" * len(cols)]
            for l in ls:
                out.append(f"| {NOMBRES[l]} | {a(l, rpc, esc, 'p50_ms')['n']} | " +
                           " | ".join(celda(a(l, rpc, esc, k), unidad[k]) for k, _ in cols) + " |")
            con_aviso = [f for f in filas if f["valida"] == "si" and f["rpc"] == rpc and f["escenario"] == esc and f["avisos"]]
            avisos = [f"{NOMBRES[f['lenguaje']]} r{f['rep']}: {f['avisos']}"     # mismo orden que las filas de la tabla
                      for f in sorted(con_aviso, key=lambda f: (LENGUAJES.index(f["lenguaje"]), int(f["rep"])))]
            out += [""] + ([f"Avisos: {'; '.join(avisos)}.", ""] if avisos else [])
    lcols = [("arranque_s", "Arranque s"), ("reposo_cpu_pct", "CPU reposo %"), ("reposo_mem_mib", "Mem. reposo MiB"),
             ("imagen_mib", "Imagen MiB")]
    out += ["## Por lenguaje (todas sus corridas válidas)", "", "| Lenguaje | n | " + " | ".join(t for _, t in lcols) + " |",
            "|---|---:|" + "---:|" * len(lcols)]
    for l in LENGUAJES:
        if a(l, "todos", "todos", "arranque_s"):
            out.append(f"| {NOMBRES[l]} | {a(l, 'todos', 'todos', 'arranque_s')['n']} | " +
                       " | ".join(celda(a(l, "todos", "todos", k), unidad[k]) for k, _ in lcols) + " |")
    out += [""] + tabla_tramos(tr)
    malas = [f for f in filas if f["valida"] != "si"]
    if malas:
        out += ["", "## Corridas no válidas", "", "| Corrida | Motivo |", "|---|---|"]
        out += [f"| `{f['dir']}` | {f['motivo']} |" for f in malas]
    return "\n".join(out) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--raiz", default="results/raw"); ap.add_argument("--salida", default="results/processed")
    a = ap.parse_args()
    raiz, salida = Path(a.raiz), Path(a.salida)
    dirs = sorted(p for p in raiz.glob("*/*/*/run-*") if p.is_dir())
    if not dirs: raise SystemExit(f"no hay corridas en {raiz}/<lenguaje>/<rpc>/<escenario>/run-*")
    filas, mans = [], []
    for d in dirs:
        f, m = corrida(d, raiz)
        filas.append(f)
        if m: mans.append(m)
    # un reintento valido reemplaza a otro intento valido de la misma repeticion (se conserva el ultimo)
    vistos = {}
    for f in filas:
        if f["valida"] != "si": continue
        clave = (f["lenguaje"], f["rpc"], f["escenario"], f["rep"])
        if clave in vistos: vistos[clave].update(valida="no", motivo=f"reemplazada por {f['intento']}")
        vistos[clave] = f
    agr = {}
    for met, unidad, por_grupo in METRICAS:
        grupos = {}
        for f in filas:
            if f["valida"] == "si" and f.get(met) is not None:
                clave = (f["lenguaje"], f["rpc"], f["escenario"]) if por_grupo else (f["lenguaje"], "todos", "todos")
                grupos.setdefault(clave, []).append(f)
        for clave, fs in grupos.items():
            v = [x[met] for x in sorted(fs, key=lambda x: (x["rpc"], x["escenario"], x["rep"]))]
            agr[clave + (met,)] = {"lenguaje": clave[0], "rpc": clave[1], "escenario": clave[2], "metrica": met,
                                   "unidad": unidad, "n": len(v), "mediana": statistics.median(v), "min": min(v),
                                   "max": max(v), "por_corrida": ";".join(f"{x:.6g}" for x in v)}
    salida.mkdir(parents=True, exist_ok=True)
    with (salida / "corridas.csv").open("w", newline="") as fh:
        w = csv.DictWriter(fh, COLUMNAS, extrasaction="ignore"); w.writeheader(); w.writerows(filas)
    orden = lambda r: (LENGUAJES.index(r["lenguaje"]) if r["lenguaje"] in LENGUAJES else 9, r["rpc"], r["escenario"], r["metrica"])
    with (salida / "agregado.csv").open("w", newline="") as fh:
        w = csv.DictWriter(fh, ["lenguaje", "rpc", "escenario", "metrica", "unidad", "n", "mediana", "min", "max", "por_corrida"])
        w.writeheader(); w.writerows(sorted(agr.values(), key=orden))
    cond = condiciones(mans, filas, raiz)
    (salida / "condiciones.json").write_text(json.dumps(cond, indent=2, ensure_ascii=False) + "\n")
    tr = tramos(filas)
    with (salida / "tramos.csv").open("w", newline="") as fh:
        w = csv.DictWriter(fh, ["lenguaje", "rpc", "rep", "tramo_vus", "inicio_vus", "solicitudes", "p50_ms", "p95_ms", "p99_ms"])
        w.writeheader(); w.writerows(tr)
    (salida / "tablas.md").write_text(tablas(filas, agr, cond, tr))
    validas = [f for f in filas if f["valida"] == "si"]
    print(f"{len(filas)} corridas: {len(validas)} validas, {len(filas) - len(validas)} no validas -> {salida}/")
    for f in filas:
        if f["valida"] != "si": print(f"  NO VALIDA {f['dir']}: {f['motivo']}")
        elif f["faltantes"]: print(f"  FALTA {f['dir']}: {f['faltantes']}")
    for clave in sorted({(f["lenguaje"], f["rpc"], f["escenario"]) for f in filas}):
        n = sum(1 for f in validas if (f["lenguaje"], f["rpc"], f["escenario"]) == clave)
        if n < 3: print(f"  AVISO {'/'.join(clave)}: {n} corridas validas (el plan pide 3)")
    sat = sorted({f"{f['lenguaje']}/{f['rpc']}/{f['escenario']}" for f in validas if f["generador_saturado"] == "si"})
    if sat: print("  AVISO generador saturado en:", ", ".join(sat))


if __name__ == "__main__":
    main()
