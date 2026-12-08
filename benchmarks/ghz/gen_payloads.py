#!/usr/bin/env python3
"""Regenera payloads/obtener.json (1000 IDs, uno por evento) y payloads/listar.json desde data/eventos.json."""
import json
from pathlib import Path
root = Path(__file__).resolve().parents[2]
d = json.load(open(root / "data" / "eventos.json", encoding="utf-8"))
out = Path(__file__).resolve().parent / "payloads"
out.mkdir(exist_ok=True)
json.dump([{"id": e["id"]} for e in d], open(out / "obtener.json", "w"), separators=(",", ":"))
(out / "listar.json").write_text("{}\n")
