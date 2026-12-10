#!/usr/bin/env python3
"""Procesa results/raw (o results/pilot/raw) -> CSV procesados. Solo biblioteca estandar.

  python3 scripts/summarize.py [--root results/raw] [--out results/processed]

Salidas:
  runs.csv     una fila por corrida (todas, incluidas FAILED/SKIPPED), metricas derivadas de los crudos
  summary.csv  mediana y min-max entre corridas OK por lenguaje/rpc/escenario (mediana de las metricas
               por corrida; NO es un percentil global sobre todas las solicitudes)
Los resultados crudos nunca se modifican. Los de k6 se leen si existen k6-summary.json (formato de Juan José Rodas Mansilla).
"""
import argparse, csv, gzip, json, re, statistics, sys
from pathlib import Path


def read_phases(p):
    ph = {}
    if p.exists():
        for line in p.read_text().splitlines():
            k, _, v = line.partition(",")
            try: ph[k] = float(v)
            except ValueError: pass
    return ph


def parse_mem_mib(s):
    m = re.match(r"([\d.]+)\s*([KMG]i?B)", s or "")
    if not m: return None
    v, u = float(m.group(1)), m.group(2)[0]
    return v * {"K": 1 / 1024, "M": 1, "G": 1024}[u]


def window_stats(rows, container, t0, t1):
    cpu = [r["cpu"] for r in rows if r["name"] == container and t0 <= r["t"] <= t1]
    mem = [r["mem"] for r in rows if r["name"] == container and t0 <= r["t"] <= t1 and r["mem"] is not None]
    return (statistics.mean(cpu) if cpu else None, max(cpu) if cpu else None,
            statistics.mean(mem) if mem else None, max(mem) if mem else None, len(cpu))


def load_stats(p):
    rows = []
    if not p.exists(): return rows
    with p.open() as f:
        for r in csv.DictReader(f):
            try: rows.append({"t": float(r["epoch_s"]), "name": r["contenedor"], "cpu": float(r["cpu_pct"]),
                              "mem": parse_mem_mib(r["mem_usada"])})
            except (ValueError, KeyError): pass
    return rows


def ghz_metrics(p):
    abrir = gzip.open if p.suffix == ".gz" else open
    with abrir(p, "rt", encoding="utf-8") as f:
        d = json.load(f)
    lat = {x["percentage"]: x["latency"] / 1e6 for x in d.get("latencyDistribution") or []}
    codes = d.get("statusCodeDistribution") or {}
    total = d.get("count", 0); ok = codes.get("OK", 0)
    return {"tool": "ghz", "p50_ms": lat.get(50), "p95_ms": lat.get(95), "p99_ms": lat.get(99),
            "rps": d.get("rps"), "total": total, "ok": ok, "errors": total - ok,
            "error_rate": (total - ok) / total if total else None, "status_codes": json.dumps(codes)}


def k6_metrics(p):
    d = json.loads(p.read_text()); m = d.get("metrics", {})
    def val(name, key): return (m.get(name, {}).get("values") or m.get(name, {})).get(key)
    dur = "grpc_req_duration"
    reqs = val("grpc_reqs", "count") or val("iterations", "count")
    rate = val("checks", "rate")
    return {"tool": "k6", "p50_ms": val(dur, "med") or val(dur, "p(50)"), "p95_ms": val(dur, "p(95)"),
            "p99_ms": val(dur, "p(99)"), "rps": val("grpc_reqs", "rate") or val("iterations", "rate"),
            "total": reqs, "ok": None, "errors": None, "error_rate": None if rate is None else 1 - rate,
            "status_codes": ""}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default="results/raw"); ap.add_argument("--out", default="results/processed")
    a = ap.parse_args()
    root, out = Path(a.root), Path(a.out); out.mkdir(parents=True, exist_ok=True)
    runs = []
    for man in sorted(root.glob("*/*/*/run-*/manifest.json")):
        d = man.parent; m = json.loads(man.read_text())
        row = {"run_dir": str(d), "run_id": m["run_id"], "lang": m["lang"], "rpc": m["rpc"], "scenario": m["scenario"],
               "rep": m["rep"], "mode": m["mode"], "status": m["status"], "reason": m.get("reason", ""),
               "startup_s": m.get("startup_to_serving_s"), "image_mb": round(m.get("image_size_bytes", 0) / 1e6, 1)}
        ph = read_phases(d / "phases.csv"); st = load_stats(d / "stats.csv")
        svc = f"ticketera-{m['lang']}"; lg_limit = m["loadgen"]["cpus"] * 100
        if "idle_start" in ph and "idle_end" in ph:
            c, cmax, mem, memmax, n = window_stats(st, svc, ph["idle_start"], ph["idle_end"])
            row.update(idle_cpu_pct=c, idle_mem_mib=mem)
        # ventana medida = ultimos duration_s antes de load_end (el calentamiento queda antes)
        if "load_end" in ph:
            t1 = ph["load_end"]; t0 = t1 - m["params"]["duration_s"]
            c, cmax, mem, memmax, n = window_stats(st, svc, t0, t1)
            row.update(load_cpu_mean_pct=c, load_cpu_max_pct=cmax, load_mem_mean_mib=mem, load_mem_max_mib=memmax, samples=n)
            lc, lmax, *_ = window_stats(st, "ticketera-loadgen", t0, t1)
            row["loadgen_cpu_mean_pct"] = lc
            row["loadgen_saturated"] = bool(lc is not None and lc >= 0.9 * lg_limit)
        if m["status"] == "OK":
            try:
                ghz = next((x for x in (d / "ghz.json", d / "ghz.json.gz") if x.exists()), None)
                if ghz: row.update(ghz_metrics(ghz))
                elif (d / "k6-summary.json").exists(): row.update(k6_metrics(d / "k6-summary.json"))
            except (OSError, EOFError, ValueError, KeyError) as e:
                row["reason"] = f"error leyendo crudos: {e}"
        runs.append(row)

    cols = ["run_id", "lang", "rpc", "scenario", "rep", "mode", "status", "reason", "tool", "p50_ms", "p95_ms", "p99_ms", "rps",
            "total", "ok", "errors", "error_rate", "status_codes", "startup_s", "image_mb", "idle_cpu_pct", "idle_mem_mib",
            "load_cpu_mean_pct", "load_cpu_max_pct", "load_mem_mean_mib", "load_mem_max_mib", "samples",
            "loadgen_cpu_mean_pct", "loadgen_saturated", "run_dir"]
    with (out / "runs.csv").open("w", newline="") as f:
        w = csv.DictWriter(f, cols, extrasaction="ignore"); w.writeheader(); w.writerows(runs)

    metrics = ["p50_ms", "p95_ms", "p99_ms", "rps", "error_rate", "startup_s", "idle_cpu_pct", "idle_mem_mib",
               "load_cpu_mean_pct", "load_mem_max_mib"]
    groups = {}
    for r in runs:
        if r["status"] == "OK": groups.setdefault((r["lang"], r["rpc"], r["scenario"]), []).append(r)
    scols = ["lang", "rpc", "scenario", "n_ok"] + [f"{x}_{s}" for x in metrics for s in ("median", "min", "max")]
    with (out / "summary.csv").open("w", newline="") as f:
        w = csv.DictWriter(f, scols); w.writeheader()
        for (l, rpc, sc), rs in sorted(groups.items()):
            row = {"lang": l, "rpc": rpc, "scenario": sc, "n_ok": len(rs)}
            for x in metrics:
                v = [r[x] for r in rs if r.get(x) is not None]
                if v: row.update({f"{x}_median": statistics.median(v), f"{x}_min": min(v), f"{x}_max": max(v)})
            w.writerow(row)
    bad = [r for r in runs if r["status"] != "OK"]
    print(f"{len(runs)} corridas ({len(runs) - len(bad)} OK, {len(bad)} no OK) -> {out}/runs.csv, summary.csv")
    sat = [r["run_id"] for r in runs if r.get("loadgen_saturated")]
    if sat: print("AVISO generador saturado en:", ", ".join(sat), file=sys.stderr)


if __name__ == "__main__":
    main()
