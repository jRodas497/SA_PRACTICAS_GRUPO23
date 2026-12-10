#!/usr/bin/env python3
"""Graficas SVG de los resultados procesados. Solo biblioteca estandar.

  python3 scripts/graficas.py [--entrada results/processed] [--salida results/charts]

Lee agregado.csv, corridas.csv y condiciones.json (salidas de scripts/procesar.py) y escribe un SVG por
metrica. El SVG es a la vez la imagen y su fuente editable (texto plano). Trae modo claro y oscuro, y cada
barra lleva un <title> con la mediana, el rango y el valor de cada corrida (se ve al pasar el puntero si
se abre el SVG en el navegador). Barra = mediana de las corridas validas; linea = minimo-maximo.
Cada combinacion de RPC y escenario va en su propio panel con su propia escala: no se comparan entre si.
"""
import argparse, csv, json, math, statistics, sys
from pathlib import Path
from xml.sax.saxutils import escape

sys.dont_write_bytecode = True
from procesar import ESCENARIOS, LENGUAJES, NOMBRES, numero

# colores de la guia de visualizacion, validados con su validador: serie unica (s1), rampa ordinal
# p50/p95/p99 (o1-o3) y un color por lenguaje en orden fijo go, rust, dotnet, java (c0-c3)
CLARO = {"sup": "#ffffff", "tinta": "#191919", "tinta2": "#666666", "rej": "#e7e7e7", "eje": "#c2c2c2",
         "s1": "#257de0", "o1": "#84b9f3", "o2": "#257de0", "o3": "#0f4a96",
         "c0": "#257de0", "c1": "#f47230", "c2": "#00b894", "c3": "#f2a600"}
OSCURO = {"sup": "#191919", "tinta": "#efefef", "tinta2": "#9c9c9c", "rej": "#303030", "eje": "#474747",
          "s1": "#338ced", "o1": "#1757ac", "o2": "#338ced", "o3": "#9dc8f7",
          "c0": "#338ced", "c1": "#e76624", "c2": "#00a888", "c3": "#d28e05"}


def colores(c):
    # hex fijos (no variables CSS) para que cualquier visor de SVG los entienda; el oscuro va en @media
    return (f"text{{fill:{c['tinta']}}} .sec{{fill:{c['tinta2']}}} .fondo{{fill:{c['sup']}}} .rej{{stroke:{c['rej']}}} "
            f".base{{stroke:{c['eje']}}} .lim{{stroke:{c['tinta2']}}} .bigote{{stroke:{c['tinta']}}} .anillo{{stroke:{c['sup']}}} "
            f".guia{{stroke:{c['tinta2']}}} " + " ".join(f".{k}{{fill:{c[k]}}}" for k in ("s1", "o1", "o2", "o3", "c0", "c1", "c2", "c3"))
            + " " + " ".join(f".l{i}{{stroke:{c[f'c{i}']}}}" for i in range(4)))


ESTILO = f"""<style>
text{{font-family:system-ui,-apple-system,"Segoe UI",sans-serif}}
.t{{font-size:16px;font-weight:600}} .st{{font-size:12px}} .pt{{font-size:13px;font-weight:600}}
.num{{font-size:11px;font-variant-numeric:tabular-nums}} .cat{{font-size:12px}} .nota{{font-size:10.5px}}
.rej,.base,.lim{{stroke-width:1}} .bigote{{stroke-width:1.5;fill:none}} .anillo{{stroke-width:4.5;fill:none}}
.linea{{stroke-width:2;fill:none;stroke-linejoin:round;stroke-linecap:round}} .guia{{stroke-width:1}}
.hit{{fill:transparent}} .marca:hover .barra{{opacity:.75}} .marca:hover .punto{{opacity:.75}}
{colores(CLARO)}
@media (prefers-color-scheme: dark){{{colores(OSCURO)}}}
</style>"""
M, PANEL, SEP, ALTO = 24, 440, 32, 160          # margen, ancho de panel, separacion, alto del area de datos
FILA = 52 + ALTO + 52                            # titulo y unidad + datos + nombre, n y aviso bajo cada lenguaje
SAT = "▲ gen. saturado"

# archivo, titulo, subtitulo, unidad del eje, series (metrica, clase, nombre), serie rotulada, limite
POR_GRUPO = [
    ("latencia", "Latencia por percentil", "Rótulo: p99. Incluye todas las solicitudes de la ventana de medición.", "ms",
     [("p50_ms", "o1", "p50"), ("p95_ms", "o2", "p95"), ("p99_ms", "o3", "p99")], 2, None),
    ("rps", "Throughput exitoso", "Solicitudes con estado OK / duración de la medición (el total con errores está en las tablas).",
     "solicitudes OK/s", [("rps_ok", "s1", "RPS exitoso")], 0, None),
    ("errores", "Tasa de errores", "(denominador − OK) / denominador: solicitudes terminadas (ghz) o intentos (k6); "
     "incluye los cortes de fin de ventana de ghz.", "% de solicitudes", [("tasa_errores_pct", "s1", "errores")], 0, None),
    ("cpu_carga", "CPU del servicio bajo carga", "Media de las muestras en la ventana de medición; 100 % = 1 vCPU, "
     "el límite del contenedor.", "% de 1 vCPU", [("carga_cpu_pct", "s1", "CPU media")], 0, 100),
    ("memoria_carga", "Memoria máxima del servicio bajo carga", "Máximo de las muestras (uso − caché inactiva, como "
     "docker stats) en la ventana de medición; límite 512 MiB.", "MiB", [("carga_mem_max_mib", "s1", "memoria máxima")], 0, None),
]
# archivo, titulo, subtitulo, paneles (metrica, titulo del panel, unidad)
POR_LENGUAJE = [
    ("reposo", "Recursos en reposo", "Ventana de reposo tras SERVING y antes del calentamiento; todas las corridas válidas.",
     [("reposo_cpu_pct", "CPU (media)", "% de 1 vCPU"), ("reposo_mem_mib", "Memoria (media)", "MiB")]),
    ("arranque", "Tiempo de arranque hasta SERVING", "Desde docker start hasta la primera sonda SERVING (sondeo cada "
     "0.1 s, imagen ya descargada); todas las corridas válidas.", [("arranque_s", "Arranque", "s")]),
    ("imagen", "Tamaño de la imagen", "Capas sin comprimir de la etiqueta exacta, leídas de la API de Docker.",
     [("imagen_mib", "Imagen sin comprimir", "MiB")]),
]


def esc(t):
    return escape(str(t), {'"': "&quot;"})


def escala(vmax):
    if vmax <= 0: return 0.25, 1.0                  # todo en cero: eje de 0 a 1
    bruto = vmax / 4
    p = 10 ** math.floor(math.log10(bruto))
    paso = next(m * p for m in (1, 2, 2.5, 5, 10) if m * p >= bruto)
    return paso, paso * math.ceil(vmax / paso - 1e-9)


def marca_eje(v, tope):
    if v == 0: return "0"
    return f"{v / 1000:g} mil" if tope >= 10000 else f"{v:g}"


def barra(x, ytop, w, ybase, clase):
    h = ybase - ytop
    if h <= 0.5: return ""                           # valor cero: no se dibuja nada
    r = min(4, h, w / 2)                             # extremo de datos redondeado, base recta
    return (f'<path class="barra {clase}" d="M{x:.1f},{ybase:.1f}V{ytop + r:.1f}Q{x:.1f},{ytop:.1f} {x + r:.1f},{ytop:.1f}'
            f'H{x + w - r:.1f}Q{x + w:.1f},{ytop:.1f} {x + w:.1f},{ytop + r:.1f}V{ybase:.1f}Z"/>')


def envolver(texto, ancho_px, px_letra=5.6):
    lineas, actual, n = [], "", int(ancho_px / px_letra)
    for palabra in texto.split():
        if actual and len(actual) + 1 + len(palabra) > n:
            lineas.append(actual); actual = palabra
        else:
            actual = f"{actual} {palabra}".strip()
    return lineas + ([actual] if actual else [])


def ejes(izq, base, ancho, paso, tope):
    out, y = [], (lambda v: base - ALTO * v / tope)
    for i in range(round(tope / paso) + 1):
        yy = y(i * paso)
        if i: out.append(f'<line class="rej" x1="{izq}" x2="{izq + ancho}" y1="{yy:.1f}" y2="{yy:.1f}"/>')
        out.append(f'<text class="num sec" x="{izq - 6}" y="{yy + 4:.1f}" text-anchor="end">{marca_eje(i * paso, tope)}</text>')
    return out


def panel_lineas(x0, y0, titulo, unidad, cortes, series, nota=""):
    """Una linea por lenguaje sobre categorias ordenadas (tramos de VUs); series: {lenguaje: [valores por corte]}."""
    out = [f'<text class="pt" x="{x0}" y="{y0 + 14}">{esc(titulo)}</text>',
           f'<text class="num sec" x="{x0}" y="{y0 + 34}">{esc(unidad)}</text>']
    izq, base, ancho = x0 + 48, y0 + 52 + ALTO, PANEL - 48 - 56     # a la derecha va el nombre de cada linea
    med = {l: [statistics.median(v) if v else None for v in vs] for l, vs in series.items()}
    paso, tope = escala(max(x for m in med.values() for x in m if x is not None))
    y = lambda v: base - ALTO * v / tope
    xs = [izq + ancho * (i + 0.5) / len(cortes) for i in range(len(cortes))]
    out += ejes(izq, base, ancho, paso, tope)
    out += [f'<text class="num sec" x="{x:.1f}" y="{base + 16}" text-anchor="middle">{esc(c)}</text>' for x, c in zip(xs, cortes)]
    out.append(f'<text class="nota sec" x="{izq + ancho / 2:.1f}" y="{base + 32}" text-anchor="middle">VUs activos</text>')
    if nota: out.append(f'<text class="nota sec" x="{izq + ancho / 2:.1f}" y="{base + 46}" text-anchor="middle">{esc(nota)}</text>')
    finales = []
    for l in [l for l in LENGUAJES if l in med]:
        i = LENGUAJES.index(l)                       # el color sigue al lenguaje, no a su posicion
        pts = [(xs[j], y(v), j) for j, v in enumerate(med[l]) if v is not None]
        out.append(f'<polyline class="linea l{i}" points="{" ".join(f"{a:.1f},{b:.1f}" for a, b, _ in pts)}"/>')
        for a, b, j in pts:
            vs = "; ".join(numero(v, "ms") for v in series[l][j])
            out += [f'<g class="marca"><title>{esc(NOMBRES[l])} · {esc(cortes[j])} VUs: {numero(med[l][j], "ms")} ms '
                    f'(mediana de {len(series[l][j])}; por corrida: {esc(vs)})</title>',
                    f'<circle class="hit" cx="{a:.1f}" cy="{b:.1f}" r="12"/><circle class="fondo" cx="{a:.1f}" cy="{b:.1f}" r="6"/>'
                    f'<circle class="punto c{i}" cx="{a:.1f}" cy="{b:.1f}" r="4"/></g>']
        finales.append([pts[-1][1], pts[-1][1], pts[-1][0], l])
    finales.sort()
    for k in range(1, len(finales)):                 # nombres separados al menos 13 px; si se mueven, guia
        finales[k][1] = max(finales[k][1], finales[k - 1][1] + 13)
    for yl, yt, xl, l in finales:
        if abs(yt - yl) > 1:
            out.append(f'<line class="guia" x1="{xl + 7:.1f}" y1="{yl:.1f}" x2="{xl + 13:.1f}" y2="{yt:.1f}"/>')
        out.append(f'<text class="cat" x="{xl + 15:.1f}" y="{yt + 4:.1f}">{esc(NOMBRES[l])}</text>')
    out.append(f'<line class="base" x1="{izq}" x2="{izq + ancho}" y1="{base}" y2="{base}"/>')
    return out


def panel(x0, y0, titulo, unidad, series, datos, rotulo, limite=None, nota=""):
    """Un panel de columnas: un grupo por lenguaje y una columna por serie; nota va en una linea bajo el panel."""
    if limite: unidad += f" · la línea en {limite:g} es el límite del contenedor"   # en el eje no choca con rotulos
    out = [f'<text class="pt" x="{x0}" y="{y0 + 14}">{esc(titulo)}</text>',
           f'<text class="num sec" x="{x0}" y="{y0 + 34}">{esc(unidad)}</text>']
    izq, base = x0 + 48, y0 + 52 + ALTO
    ancho = PANEL - 48 - 8
    langs = [l for l in LENGUAJES if any(datos.get(l, {}).get(m) for m, _, _ in series)]
    vmax = max([a["max"] for l in langs for m, _, _ in series if (a := datos[l].get(m))] + [limite or 0])
    paso, tope = escala(vmax)
    y = lambda v: base - ALTO * v / tope
    out += ejes(izq, base, ancho, paso, tope)
    if limite:
        out.append(f'<line class="lim" x1="{izq}" x2="{izq + ancho}" y1="{y(limite):.1f}" y2="{y(limite):.1f}"/>')
    banda, wb, gap = ancho / max(len(langs), 1), 24, 2
    ancho_grupo = len(series) * wb + (len(series) - 1) * gap
    for j, l in enumerate(langs):
        cx = izq + banda * (j + 0.5)
        for k, (met, clase, nombre) in enumerate(series):
            a = datos[l].get(met)
            if not a: continue
            bx = cx - ancho_grupo / 2 + k * (wb + gap)
            bc, u = bx + wb / 2, a["unidad"]
            corridas = "; ".join(numero(float(v), u) for v in a["por_corrida"].split(";"))
            out.append(f'<g class="marca"><title>{esc(NOMBRES[l])} · {esc(nombre)}: {numero(a["mediana"], u)} {esc(u)} '
                       f'(mediana de {a["n"]}; mín {numero(a["min"], u)}, máx {numero(a["max"], u)})&#10;'
                       f'Por corrida: {esc(corridas)}</title>')
            out.append(f'<rect class="hit" x="{bx - 2:.1f}" y="{y0 + 44}" width="{wb + 4}" height="{base - y0 - 44:.1f}"/>')
            out.append(barra(bx, y(a["mediana"]), wb, base, clase))
            if a["n"] > 1 and a["max"] > a["min"]:
                d = (f"M{bc:.1f},{y(a['min']):.1f}V{y(a['max']):.1f}M{bc - 4:.1f},{y(a['min']):.1f}H{bc + 4:.1f}"
                     f"M{bc - 4:.1f},{y(a['max']):.1f}H{bc + 4:.1f}")
                out += [f'<path class="anillo" d="{d}"/>', f'<path class="bigote" d="{d}"/>']
            out.append("</g>")
            if k == rotulo:
                ty = min(y(a["mediana"]), y(a["max"])) - 6
                out.append(f'<text class="num" x="{bc:.1f}" y="{ty:.1f}" text-anchor="middle">{numero(a["mediana"], u)}</text>')
        n = max(datos[l][m]["n"] for m, _, _ in series if datos[l].get(m))
        out += [f'<text class="cat" x="{cx:.1f}" y="{base + 18}" text-anchor="middle">{esc(NOMBRES[l])}</text>',
                f'<text class="nota sec" x="{cx:.1f}" y="{base + 32}" text-anchor="middle">n = {n}</text>']
    if nota:
        out.append(f'<text class="nota sec" x="{izq}" y="{base + 46}">{esc(nota)}</text>')
    out.append(f'<line class="base" x1="{izq}" x2="{izq + ancho}" y1="{base}" y2="{base}"/>')
    return out


def documento(titulo, subtitulo, cuerpo, columnas, alto_cuerpo, pie, leyenda=None):
    ancho = 2 * M + columnas * PANEL + (columnas - 1) * SEP
    cab = [f'<text class="t" x="{M}" y="32">{esc(titulo)}</text>']
    y = 52
    for linea in envolver(subtitulo, ancho - 2 * M, 6.2):
        cab.append(f'<text class="st sec" x="{M}" y="{y}">{esc(linea)}</text>'); y += 16
    if leyenda:
        x = M
        for clase, nombre in leyenda:                # rectangulo para barras, trazo corto para lineas
            cab += [f'<line class="linea {clase}" x1="{x}" x2="{x + 12}" y1="{y - 4}" y2="{y - 4}"/>' if clase[0] == "l" else
                    f'<rect class="{clase}" x="{x}" y="{y - 9}" width="10" height="10" rx="2"/>',
                    f'<text class="st sec" x="{x + 16}" y="{y}">{esc(nombre)}</text>']
            x += 26 + 7 * len(nombre)
        y += 16
    top = y + 8
    pie_l = [l for p in pie for l in envolver(p, ancho - 2 * M)]
    alto = top + alto_cuerpo + 12 + 14 * len(pie_l) + M
    pie_svg = [f'<text class="nota sec" x="{M}" y="{top + alto_cuerpo + 12 + 14 * i}">{esc(l)}</text>' for i, l in enumerate(pie_l)]
    return "\n".join([f'<svg xmlns="http://www.w3.org/2000/svg" width="{ancho}" height="{alto}" '
                      f'viewBox="0 0 {ancho} {alto}" role="img" aria-label="{esc(titulo)}">', ESTILO,
                      f'<title>{esc(titulo)}</title>', f'<rect class="fondo" width="{ancho}" height="{alto}"/>', *cab,
                      f'<g transform="translate(0,{top})">', *cuerpo, "</g>", *pie_svg, "</svg>"]) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--entrada", default="results/processed"); ap.add_argument("--salida", default="results/charts")
    a = ap.parse_args()
    ent, sal = Path(a.entrada), Path(a.salida)
    agr = {}
    for r in csv.DictReader((ent / "agregado.csv").open()):
        r.update(n=int(r["n"]), mediana=float(r["mediana"]), min=float(r["min"]), max=float(r["max"]))
        agr.setdefault((r["rpc"], r["escenario"]), {}).setdefault(r["lenguaje"], {})[r["metrica"]] = r
    corridas = [f for f in csv.DictReader((ent / "corridas.csv").open()) if f["valida"] == "si"]
    cond = json.loads((ent / "condiciones.json").read_text())
    piloto = "PILOTO, no oficial · " if cond["modo"] != "official" else ""
    pie = [f"Servicio: {cond['servicio']}. Carga constante: {cond['constante']}. Venta flash: {cond['flash']}. "
           f"Generador de carga: {cond['generador']}.",
           f"Barra: mediana de las corridas válidas (n bajo cada lenguaje); línea: mínimo–máximo. {SAT} (k/n): el generador "
           "usó ≥ 90 % de su límite de CPU en k de n corridas; esas cifras miden en parte al generador.",
           f"Máquina: {cond['maquina']}. Fuente: results/processed (scripts/procesar.py) a partir de {cond['fuente']}."]
    sal.mkdir(parents=True, exist_ok=True)
    combos = [(r, e) for r in ("obtener", "listar") for e in ESCENARIOS if (r, e) in agr]
    filas_p = math.ceil(len(combos) / 2)
    for nombre, titulo, sub, unidad, series, rotulo, limite in POR_GRUPO:
        cuerpo = []
        for i, (rpc, esc_) in enumerate(combos):
            grupo = [f for f in corridas if f["rpc"] == rpc and f["escenario"] == esc_]
            sat = []
            for l in LENGUAJES:
                fs = [f for f in grupo if f["lenguaje"] == l]
                k = sum(f["generador_saturado"] == "si" for f in fs)
                if k: sat.append(f"{NOMBRES[l]} {k}/{len(fs)}")
            cuerpo += panel(M + (i % 2) * (PANEL + SEP), (i // 2) * (FILA + 24), f"{rpc} · {ESCENARIOS[esc_]}", unidad,
                            series, agr[(rpc, esc_)], rotulo, limite, f"{SAT}: {', '.join(sat)}" if sat else "")
        ley = [(c, n) for _, c, n in series] if len(series) > 1 else None
        sub_c = f"{sub} Cada panel tiene su propia escala: no comparar entre paneles."
        (sal / f"{nombre}.svg").write_text(documento(piloto + titulo, sub_c, cuerpo, 2 if len(combos) > 1 else 1,
                                                     filas_p * (FILA + 24) - 24, pie, ley))
    todos = agr.get(("todos", "todos"), {})
    for nombre, titulo, sub, paneles in POR_LENGUAJE:
        cuerpo = []
        for i, (met, ptitulo, unidad) in enumerate(paneles):
            cuerpo += panel(M + i * (PANEL + SEP), 0, ptitulo, unidad, [(met, "s1", ptitulo.lower())], todos, 0)
        pie_l = ["Barra: mediana de las corridas válidas (n bajo cada lenguaje); línea: mínimo–máximo.",
                 f"Servicio: {cond['servicio']}.", pie[2]]
        (sal / f"{nombre}.svg").write_text(documento(piloto + titulo, sub, cuerpo, len(paneles), FILA, pie_l))
    n = len(POR_GRUPO) + len(POR_LENGUAJE)
    tr = list(csv.DictReader((ent / "tramos.csv").open())) if (ent / "tramos.csv").exists() else []
    rpcs = [r for r in ("obtener", "listar") if any(t["rpc"] == r for t in tr)]
    if rpcs:
        cuerpo = []
        for i, rpc in enumerate(rpcs):
            filas = [t for t in tr if t["rpc"] == rpc]
            cortes = [c for _, c in sorted({(int(t["inicio_vus"]), t["tramo_vus"]) for t in filas})]
            series = {l: [[float(t["p95_ms"]) for t in filas if t["lenguaje"] == l and t["tramo_vus"] == c] for c in cortes]
                      for l in LENGUAJES if any(t["lenguaje"] == l for t in filas)}
            fs = [f for f in corridas if f["rpc"] == rpc and f["escenario"] == "flash"]
            sat = []
            for l in LENGUAJES:
                k = sum(f["generador_saturado"] == "si" for f in fs if f["lenguaje"] == l)
                if k: sat.append(f"{NOMBRES[l]} {k}/{sum(f['lenguaje'] == l for f in fs)}")
            cuerpo += panel_lineas(M + i * (PANEL + SEP), 0, f"{rpc} · {ESCENARIOS['flash']}", "p95, ms", cortes, series,
                                   f"{SAT}: {', '.join(sat)}" if sat else "")
        ley = [(f"l{LENGUAJES.index(l)}", NOMBRES[l]) for l in LENGUAJES if any(t["lenguaje"] == l for t in tr)]
        sub = ("p95 de las solicitudes hechas mientras había esa cantidad de VUs activos en la rampa; punto: mediana "
               "entre corridas. Mismo RPC y escenario en cada panel; los dos paneles tienen escalas propias.")
        (sal / "flash_tramos.svg").write_text(documento(piloto + "Venta flash: latencia p95 según los VUs activos", sub,
                                                        cuerpo, len(rpcs), FILA, [pie[0], f"{SAT} (k/n): el generador usó ≥ 90 % "
                                                        "de su límite de CPU en k de n corridas.", pie[2]], ley))
        n += 1
    print(f"{n} graficas -> {sal}/ ({len(combos)} combinacion{'es' if len(combos) != 1 else ''} de RPC y escenario)")


if __name__ == "__main__":
    main()
