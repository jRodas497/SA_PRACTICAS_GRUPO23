# ADR 0003: dudas abiertas

1. RPC a medir: propuesta conservadora = ambos por separado (4 x 2 x 2 x 3 = 48 corridas). Minimo 24 si el tutor confirma carga combinada o un solo RPC.
2. Rampa k6: propuesta 60 s de 0 a 500 VUs sin meseta. Cualquier meseta/descenso debe acordarse.
3. Concurrencia ghz vs VUs k6: no son equivalentes; se documentan por separado.
4. Conexiones gRPC del generador: propuesta 10 conexiones compartidas por 100 workers (evita el tope de 100 streams por conexion de Kestrel).
5. AppHost de Aspire: **resuelta** el 10/12/2026, el auxiliar confirmo que no es necesario (ADR 0002).
6. Hora de calificacion del viernes 11/12 y usuario GitHub del auxiliar: por confirmar.
7. Indice del PDF (K3S, Terraform, Ansible, Prometheus/Grafana) no coincide con el cuerpo; se sigue el cuerpo (paginas 3-8).
