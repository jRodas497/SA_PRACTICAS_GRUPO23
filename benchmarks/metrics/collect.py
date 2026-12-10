#!/usr/bin/env python3
"""Recolector de CPU y memoria por la API de Docker (la misma fuente que `docker stats`). Solo biblioteca estándar.

  collect.py ping                            sale con 0 si la API de Docker responde
  collect.py muestrear <csv> <run> <ctr>...  escribe una fila por contenedor y segundo hasta recibir SIGTERM

Sigue a los contenedores por nombre exacto mientras estén en ejecución, también a los que aparecen
después (k6 crea `ticketera-k6` para el calentamiento y otra vez para la medición). Cada fila sale de
un objeto de /containers/<id>/stats: `epoch_s` es la lectura del daemon y `previo_s` la anterior, así
que la fila describe el intervalo (previo_s, epoch_s]. Ver benchmarks/metrics/README.md.
"""
import http.client, json, os, signal, socket, sys, threading, time
from datetime import datetime
from urllib.parse import quote

COLUMNAS = ["epoch_s", "contenedor", "cpu_pct", "mem_usada", "mem_limite", "run", "previo_s", "cpu_ns",
            "mem_bytes", "mem_limite_bytes", "periodos", "periodos_limitados", "limitado_ns", "pids"]


def socket_docker():
    host = os.environ.get("DOCKER_HOST", "")
    return host[len("unix://"):] if host.startswith("unix://") else "/var/run/docker.sock"


class ConexionUnix(http.client.HTTPConnection):
    def __init__(self, ruta, timeout=None):
        super().__init__("localhost", timeout=timeout)
        self.ruta = ruta

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.ruta)


def api(ruta, timeout=5):
    c = ConexionUnix(socket_docker(), timeout)
    c.request("GET", ruta)
    r = c.getresponse()
    if r.status != 200:
        raise OSError(f"API de Docker {ruta}: HTTP {r.status}")
    return json.loads(r.read())


def epoch(rfc3339):
    """'2026-12-09T04:33:44.464530123Z' -> segundos epoch (float). Python solo acepta microsegundos."""
    base, _, frac = rfc3339.rstrip("Z").partition(".")
    return datetime.fromisoformat(base + "+00:00").timestamp() + float("0." + (frac or "0"))


def fila(o, nombre, run):
    """Convierte un objeto de stats en fila; None si no hay intervalo previo o el contenedor ya no corre."""
    if o["read"].startswith("0001") or o["preread"].startswith("0001"):
        return None
    cpu, pre = o["cpu_stats"], o["precpu_stats"]
    d_cpu = cpu["cpu_usage"]["total_usage"] - pre["cpu_usage"]["total_usage"]
    d_sis = cpu.get("system_cpu_usage", 0) - pre.get("system_cpu_usage", 0)
    ncpu = cpu.get("online_cpus") or len(cpu["cpu_usage"].get("percpu_usage") or []) or 1
    pct = d_cpu / d_sis * ncpu * 100 if d_sis > 0 and d_cpu >= 0 else 0.0   # misma fórmula que docker stats
    mem = o["memory_stats"]
    est = mem.get("stats", {})
    usada = mem.get("usage", 0) - est.get("inactive_file", est.get("total_inactive_file", 0))  # sin caché, como docker stats
    lim = mem.get("limit", 0)
    thr = cpu.get("throttling_data", {})
    return {"epoch_s": f"{epoch(o['read']):.6f}", "contenedor": nombre, "cpu_pct": f"{pct:.2f}",
            "mem_usada": f"{usada / 2**20:.2f}MiB", "mem_limite": f"{lim / 2**20:.0f}MiB", "run": run,
            "previo_s": f"{epoch(o['preread']):.6f}", "cpu_ns": cpu["cpu_usage"]["total_usage"],
            "mem_bytes": usada, "mem_limite_bytes": lim, "periodos": thr.get("periods", 0),
            "periodos_limitados": thr.get("throttled_periods", 0), "limitado_ns": thr.get("throttled_time", 0),
            "pids": o.get("pids_stats", {}).get("current", "")}


def muestrear(csv_path, run, nombres):
    candado = threading.Lock()
    salida = open(csv_path, "w", buffering=1, encoding="utf-8")
    salida.write(",".join(COLUMNAS) + "\n")
    activos = {}   # id -> hilo

    def escribir(f):
        with candado:
            salida.write(",".join(str(f[c]) for c in COLUMNAS) + "\n")

    def avisar(msg):
        print(f"[collect] {time.strftime('%H:%M:%S')} {msg}", file=sys.stderr, flush=True)

    def seguir(cid, nombre):
        try:
            c = ConexionUnix(socket_docker())
            c.request("GET", f"/containers/{cid}/stats?stream=true")
            for linea in c.getresponse():
                o = json.loads(linea)
                if o["read"].startswith("0001"):
                    break                              # el contenedor se detuvo
                f = fila(o, nombre, run)
                if f:
                    escribir(f)
        except (OSError, ValueError, KeyError) as e:
            avisar(f"{nombre}: flujo interrumpido ({e})")
        finally:
            activos.pop(cid, None)

    def terminar(*_):
        with candado:                                  # no cortar una fila a la mitad
            salida.flush()
            os._exit(0)

    signal.signal(signal.SIGTERM, terminar)
    signal.signal(signal.SIGINT, terminar)
    filtro = quote(json.dumps({"name": [f"^/{n}$" for n in nombres]}))
    while True:
        try:
            for ctr in api(f"/containers/json?filters={filtro}"):
                if ctr["Id"] not in activos:
                    nombre = ctr["Names"][0].lstrip("/")
                    h = threading.Thread(target=seguir, args=(ctr["Id"], nombre), daemon=True)
                    activos[ctr["Id"]] = h
                    h.start()
                    avisar(f"siguiendo {nombre}")
        except (OSError, ValueError) as e:
            avisar(f"no se pudo listar contenedores ({e})")
        time.sleep(0.25)


if __name__ == "__main__":
    if sys.argv[1:2] == ["ping"]:
        try:
            c = ConexionUnix(socket_docker(), 2)
            c.request("GET", "/_ping")
            sys.exit(0 if c.getresponse().status == 200 else 1)
        except OSError:
            sys.exit(1)
    elif len(sys.argv) >= 5 and sys.argv[1] == "muestrear":
        muestrear(sys.argv[2], sys.argv[3], sys.argv[4:])
    else:
        sys.exit(__doc__)
