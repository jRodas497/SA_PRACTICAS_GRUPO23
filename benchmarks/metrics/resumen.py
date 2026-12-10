#!/usr/bin/env python3
"""Resume stats.csv por fase y mide la imagen del servicio. Solo biblioteca estándar.

  resumen.py <dir_corrida> <contenedor_servicio>

Escribe en <dir_corrida>:
  resources.json  por contenedor y fase (reposo, calentamiento, medicion): muestras, CPU % y memoria MiB
                  (media, mediana, máximo) y periodos frenados por el límite de CPU
  image.json      tamaño de la imagen del servicio sin comprimir, en bytes y MiB

Ventanas: reposo = idle_start..idle_end de phases.csv; calentamiento y medicion = <fase>.start..<fase>.end
que escriben ghz y k6. ghz escribe <fase>.end después de volcar su JSON (segundos en una corrida oficial),
así que su ventana se recorta a la duración declarada en ghz-params.env. Una muestra entra si su intervalo
completo (previo_s, epoch_s] cae dentro de la ventana. Ver benchmarks/metrics/README.md.
"""
import csv, json, statistics, sys
from datetime import datetime
from pathlib import Path
from urllib.parse import quote

sys.dont_write_bytecode = True   # no dejar __pycache__ en benchmarks/metrics al importar collect
from collect import api  # noqa: E402


def iso(p):
    """'2026-12-09T03:48:30Z' o '...30.694Z' -> epoch; None si el archivo no existe."""
    if not p.exists():
        return None
    return datetime.fromisoformat(p.read_text().strip().replace("Z", "+00:00")).timestamp()


def env(p):
    return dict(l.split("=", 1) for l in p.read_text().splitlines() if "=" in l) if p.exists() else {}


def ventanas(d):
    fases = {}
    if (d / "phases.csv").exists():
        for linea in (d / "phases.csv").read_text().splitlines():
            k, _, v = linea.partition(",")
            fases[k] = float(v)
    v = {"reposo": (fases.get("idle_start"), fases.get("idle_end"))}
    ghz = env(d / "ghz-params.env")
    for fase, arch, dur in (("calentamiento", "warmup", "WARMUP_S"), ("medicion", "measure", "DURATION_S")):
        t0, t1 = iso(d / f"{arch}.start"), iso(d / f"{arch}.end")
        if t0 is not None and t1 is not None and dur in ghz:
            t1 = min(t1, t0 + float(ghz[dur]))
        v[fase] = (t0, t1)
    return {k: (a, b) for k, (a, b) in v.items() if a is not None and b is not None and b > a}


def mib(texto):
    """'384KiB', '150.3MiB', '1.2GiB', '0B' (formato de docker stats) -> MiB; None si no se reconoce."""
    for sufijo, factor in (("KiB", 1 / 1024), ("MiB", 1), ("GiB", 1024), ("B", 1 / 2**20)):
        if texto.endswith(sufijo):
            try:
                return float(texto[: -len(sufijo)]) * factor
            except ValueError:
                return None
    return None


def tres(xs):
    return {"media": round(statistics.mean(xs), 2), "mediana": round(statistics.median(xs), 2),
            "max": round(max(xs), 2)} if xs else None


def resumir(filas, t0, t1):
    # sin previo_s (CSV del respaldo) se supone el intervalo nominal de 1 s
    dentro = [f for f in filas if float(f.get("previo_s") or float(f["epoch_s"]) - 1) >= t0 and float(f["epoch_s"]) <= t1]
    if not dentro:
        return {"muestras": 0}
    r = {"muestras": len(dentro),
         "cpu_pct": tres([float(f["cpu_pct"]) for f in dentro]),
         "mem_mib": tres([m for m in (mib(f["mem_usada"]) for f in dentro) if m is not None])}
    ts = [float(f["epoch_s"]) for f in dentro]
    r["hueco_max_s"] = round(max((b - a for a, b in zip(ts, ts[1:])), default=0), 3)
    if dentro[0].get("periodos"):
        # contadores acumulados: la fila previa a la ventana da la base
        i = filas.index(dentro[0])
        base = filas[i - 1] if i > 0 else dentro[0]
        per = int(dentro[-1]["periodos"]) - int(base["periodos"])
        lim = int(dentro[-1]["periodos_limitados"]) - int(base["periodos_limitados"])
        r["periodos"], r["periodos_limitados"] = per, lim
        r["limitado_pct"] = round(100 * lim / per, 1) if per else 0.0
    return r


def imagen(contenedor):
    info = api(f"/containers/{contenedor}/json")
    ref, iid = info["Config"]["Image"], info["Image"]
    lista = api("/images/json?manifests=1&filters=" + quote(json.dumps({"reference": [ref]})))
    im = next((i for i in lista if i["Id"] == iid), None)
    if im is None:
        raise OSError(f"no se encontró la imagen {ref} ({iid})")
    man = [m for m in im.get("Manifests") or [] if m.get("Kind") == "image" and m.get("Available")]
    if man:   # almacén de containerd: Size de inspect = comprimido + sin comprimir
        sin, comp, disco, almacen = man[0]["ImageData"]["Size"]["Unpacked"], man[0]["Size"]["Content"], im["Size"], "containerd"
    else:     # graphdriver (overlay2): Size ya es el tamaño sin comprimir
        sin, comp, disco, almacen = im["Size"], None, im["Size"], "graphdriver"
    return {"imagen": ref, "id": iid, "sin_comprimir_bytes": sin, "sin_comprimir_mib": round(sin / 2**20, 1),
            "comprimido_bytes": comp, "disco_bytes": disco, "almacen": almacen,
            "definicion": "capas sin comprimir de la etiqueta exacta (API de Docker; con overlay2 = docker image inspect .Size)"}


def main(d, servicio):
    d = Path(d)
    filas = list(csv.DictReader((d / "stats.csv").open())) if (d / "stats.csv").exists() else []
    por_ctr = {}
    for f in filas:
        por_ctr.setdefault(f["contenedor"], []).append(f)
    v = ventanas(d)
    res = {"servicio": servicio, "ventanas": {k: [round(a, 3), round(b, 3)] for k, (a, b) in v.items()},
           "contenedores": {c: {k: resumir(fs, a, b) for k, (a, b) in v.items()} for c, fs in sorted(por_ctr.items())}}
    if not filas:
        res["aviso"] = "stats.csv vacío o ausente: no hay muestras (no se inventan)"
    (d / "resources.json").write_text(json.dumps(res, indent=2, ensure_ascii=False) + "\n")
    try:
        (d / "image.json").write_text(json.dumps(imagen(servicio), indent=2, ensure_ascii=False) + "\n")
    except (OSError, KeyError, ValueError) as e:
        (d / "image.json").write_text(json.dumps({"error": str(e)}, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
