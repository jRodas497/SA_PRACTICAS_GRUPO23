#!/usr/bin/env python3
"""Escribe manifest.json de una corrida: manifest.py <salida.json> clave=valor ...
Claves con prefijo 'json:' se interpretan como JSON (numeros, objetos); el resto son cadenas."""
import json, sys
out, items = sys.argv[1], sys.argv[2:]
m = {}
for it in items:
    k, _, v = it.partition("=")
    if k.startswith("json:"):
        k = k[5:]
        try:
            v = json.loads(v)
        except ValueError:
            pass
    m[k] = v
with open(out, "w", encoding="utf-8") as f:
    json.dump(m, f, indent=2, ensure_ascii=False)
    f.write("\n")
