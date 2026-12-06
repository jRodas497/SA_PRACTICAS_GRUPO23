#!/usr/bin/env python3
"""Genera data/eventos.json de forma determinista (1000 eventos ficticios).

Uso: python3 data/generar_eventos.py [--seed 20261204]
Misma semilla -> mismo archivo byte a byte. Actualiza data/eventos.json.sha256.
"""
import argparse, hashlib, json, random
from datetime import datetime, timedelta, timezone
from pathlib import Path

N = 1000
TIPOS = ["Concierto", "Festival", "Recital", "Noche", "Gira", "Show", "Encuentro", "Gala"]
GENEROS = ["Rock", "Pop", "Jazz", "Salsa", "Electronica", "Folk", "Metal", "Reggae", "Cumbia", "Clasica"]
ARTISTAS = ["Los Quetzales", "Volcan Azul", "Marimba Nova", "Eco Maya", "Tikal Beat",
            "Lago Atitlan", "Cobaneros", "Fuego y Ceniza", "Sol de Antigua", "Jade Sound"]
SEDES = ["Estadio Ficticio", "Teatro Central", "Arena Norte", "Parque del Sol", "Foro Sur",
         "Auditorio Maya", "Domo Oriente", "Plaza Mayor"]
CIUDADES = ["Ciudad de Guatemala", "Antigua Guatemala", "Quetzaltenango", "Cobán", "Escuintla", "Flores"]


def generar(seed: int):
    rnd = random.Random(seed)
    base = datetime(2027, 1, 1, 18, 0, 0, tzinfo=timezone.utc)
    out = []
    for i in range(1, N + 1):
        tipo, gen, art = rnd.choice(TIPOS), rnd.choice(GENEROS), rnd.choice(ARTISTAS)
        fecha = base + timedelta(days=rnd.randrange(0, 730), hours=rnd.randrange(0, 6))
        out.append({
            "id": f"EVT-{i:04d}",
            "nombre": f"{tipo} de {gen} con {art} #{i}",
            "descripcion": f"Evento ficticio de {gen.lower()} presentado por {art}. "
                           f"Apertura de puertas dos horas antes. Generado para benchmark (id {i}).",
            "fecha": fecha.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "ubicacion": f"{rnd.choice(SEDES)}, {rnd.choice(CIUDADES)}",
        })
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=20261204)
    seed = ap.parse_args().seed
    here = Path(__file__).resolve().parent
    data = json.dumps(generar(seed), ensure_ascii=False, indent=2) + "\n"
    (here / "eventos.json").write_text(data, encoding="utf-8", newline="\n")
    h = hashlib.sha256(data.encode("utf-8")).hexdigest()
    (here / "eventos.json.sha256").write_text(f"{h}  eventos.json\n")
    print(f"eventos.json seed={seed} sha256={h}")
