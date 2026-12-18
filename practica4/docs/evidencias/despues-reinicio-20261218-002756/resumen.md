# Verificación: despues-reinicio

- Inicio: 2026-12-18 00:27:56 CST
- Ejecutado en: cp por mnl
- Espera configurada: 600 s

## Tiempos de recuperación (desde que empezó este script)

- API server respondiendo /readyz: 0 s0
- Todos los nodos Ready: 0 s0
- 3 réplicas listas: 0 s0

## Comprobaciones

- **OK** 2 nodos, todos Ready
- **OK** Deployment ticketera-demo: 3/3 réplicas listas
- **OK** pods repartidos en 2 nodos: cp=1 worker1=2 
- **OK** NodePort 10.77.0.10:30080: 6/6 respuestas (ver 07-http.txt)
- **OK** NodePort 10.77.0.11:30080: 6/6 respuestas (ver 07-http.txt)

- Fin: 2026-12-18 00:27:57 CST
- Resultado: todas las comprobaciones OK
