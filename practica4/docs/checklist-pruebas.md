# Checklist de pruebas — despliegue y reinicio

Criterios acordados para el primer despliegue:

| Criterio | Cómo se comprueba |
|---|---|
| cp y worker1 en Ready | `verificar.sh`: comprobación de nodos |
| 3 réplicas listas | `verificar.sh`: réplicas listas del Deployment |
| Pods en ambos nodos | `verificar.sh`: reparto por nodo (`kubectl get pods -o wide`) |
| NodePort responde desde la IP de cada nodo | `verificar.sh`: `curl <IP>:30080` en cada nodo (la respuesta incluye pod y nodo) |
| El clúster vuelve a Ready tras reiniciar ambas VM sin intervención | Prueba de reinicio, abajo |

| Dato | Valor |
|---|---|
| Namespace | `ticketera` |
| Deployment / Service | `ticketera-demo` |
| Imagen | `nginx:1.27.3-alpine` |
| NodePort | `30080` |

## Procedimiento (en cp, usuario sin root, desde `practica4/`)

1. `./scripts/desplegar.sh` → retira el taint de cp, aplica los manifiestos y espera el rollout.
2. `./scripts/verificar.sh antes-reinicio` → debe terminar con todas las comprobaciones OK.
3. Reiniciar las dos VM a la vez (`sudo reboot` en cada una, o desde el hipervisor). Anotar la hora.
   No tocar nada en los nodos después del arranque.
4. Al volver a entrar a cp: `./scripts/verificar.sh despues-reinicio --esperar 600`.
5. Si falla, conservar la carpeta de evidencia, diagnosticar con I1/I2 y repetir una prueba limpia. No borrar
   la corrida fallida.

## Resultados

| Prueba | Fecha y hora | Resultado | Evidencia |
|---|---|---|---|
| Despliegue | PENDIENTE | PENDIENTE | `docs/evidencias/despliegue-*` |
| Antes del reinicio | PENDIENTE | PENDIENTE | `docs/evidencias/antes-reinicio-*` |
| Después del reinicio | PENDIENTE | PENDIENTE | `docs/evidencias/despues-reinicio-*` |
| Drain / uncordon | PENDIENTE | PENDIENTE | `docs/evidencias/drain-*` |

Solo se llenan con salidas reales de `verificar.sh`.
