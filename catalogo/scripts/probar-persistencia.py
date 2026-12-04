#!/usr/bin/env python3
"""Ejecuta las pruebas contra PostgreSQL desechable; requiere Docker, Maven y Java."""
import os
from pathlib import Path
import subprocess
import uuid


def main():
    nombre = f"catalogo-test-{uuid.uuid4().hex[:12]}"
    creado = False
    try:
        subprocess.run([
            "docker", "run", "-d", "--name", nombre,
            "-e", "POSTGRES_DB=catalogo_test", "-e", "POSTGRES_USER=catalogo_test",
            "-e", "POSTGRES_PASSWORD=isolated-test-only",
            "-p", "127.0.0.1::5432", "postgres:17",
        ], check=True)
        creado = True
        # Esperar a que termine la inicialización del servidor PostgreSQL.
        subprocess.run([
            "docker", "exec", nombre, "sh", "-c",
            'for i in $(seq 1 60); do pg_isready -h 127.0.0.1 -U catalogo_test '
            '-d catalogo_test >/dev/null && exit 0; sleep 1; done; exit 1',
        ], check=True)
        publicado = subprocess.check_output(
            ["docker", "port", nombre, "5432/tcp"], text=True).strip()
        entorno = {
            **os.environ, "DB_HOST": "127.0.0.1", "DB_PORT": publicado.rsplit(":", 1)[1],
            "DB_NAME": "catalogo_test", "DB_USER": "catalogo_test",
            "DB_PASSWORD": "isolated-test-only", "CATALOGO_DB_TEST": "true",
        }
        subprocess.run(["mvn", "-B", "-ntp", "verify"], env=entorno,
                       cwd=Path(__file__).resolve().parents[1], check=True)
    finally:
        if creado:
            subprocess.run(["docker", "rm", "-f", "-v", nombre], check=True)


if __name__ == "__main__":
    main()
