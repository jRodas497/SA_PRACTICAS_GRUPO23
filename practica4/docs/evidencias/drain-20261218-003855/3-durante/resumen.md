# Verificación: durante-drain

- Inicio: 2026-12-18 00:39:43 CST
- Ejecutado en: cp por mnl
- Espera configurada: 0 s

## Comprobaciones

- **FALLA** nodos: 2 en total, 1 sin Ready (ver 01-nodos.txt)
- **OK** Deployment ticketera-demo: 3/3 réplicas listas
- **FALLA** pods en menos de 2 nodos: cp=3 
- **OK** NodePort 10.77.0.10:30080: 6/6 respuestas (ver 07-http.txt)
- **OK** NodePort 10.77.0.11:30080: 6/6 respuestas (ver 07-http.txt)

- Fin: 2026-12-18 00:39:44 CST
- Resultado: 2 comprobación(es) con FALLA
