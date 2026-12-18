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

| Prueba | Fecha y hora (CST) | Resultado | Evidencia |
|---|---|---|---|
| Despliegue | 2026-12-18 00:22:40 | OK: 2 nodos Ready, 3/3 réplicas (cp=1, worker1=2), 6/6 respuestas en cada IP | [despliegue-20261218-002240](evidencias/despliegue-20261218-002240/resumen.md) |
| Antes del reinicio | 2026-12-18 00:23:04 | OK: 2 nodos Ready, 3/3 réplicas (cp=1, worker1=2), 6/6 respuestas en cada IP | [antes-reinicio-20261218-002304](evidencias/antes-reinicio-20261218-002304/resumen.md) |
| Después del reinicio | 2026-12-18 00:27:56 | OK: 2 nodos Ready, 3/3 réplicas (cp=1, worker1=2), 6/6 respuestas en cada IP | [despues-reinicio-20261218-002756](evidencias/despues-reinicio-20261218-002756/resumen.md) |
| Drain / uncordon | PENDIENTE | PENDIENTE | `docs/evidencias/drain-*` |

Solo se llenan con salidas reales de `verificar.sh`.

### Prueba de reinicio: lo que muestra la evidencia

- **Hubo reinicio de las dos máquinas.** En la corrida de después, todos los pods tienen `RESTARTS 1`: los
  estáticos del control plane (`etcd-cp`, `kube-apiserver-cp`, `kube-controller-manager-cp`, `kube-scheduler-cp`),
  Cilium, kube-proxy, CoreDNS y las tres réplicas de nginx. En la corrida de antes tenían `0`.
  Ver [03-despliegue.txt](evidencias/despues-reinicio-20261218-002756/03-despliegue.txt) y
  [02-kube-system.txt](evidencias/despues-reinicio-20261218-002756/02-kube-system.txt).
- **Hora aproximada del reinicio.** A las 00:27:56 los contenedores de worker1 se habían reiniciado hacía 3m15s y
  los de cp hacía 3m4s. Es decir, worker1 arrancó hacia las 00:24:41 y cp hacia las 00:24:52.
- **Mismos pods, mismos nodos, IPs nuevas.** Los tres pods conservan su nombre y su nodo, porque no se
  reprogramaron: el kubelet de cada nodo los volvió a levantar al arrancar. Sus IPs cambiaron, porque se creó un
  sandbox nuevo, por ejemplo `zb5rh`: `192.168.0.76` → `192.168.0.151`. Por eso el Service se consulta por nombre o por NodePort,
  no por IP de pod.
- **Tiempo de recuperación.** `verificar.sh --esperar 600` empezó unos 3 minutos después del arranque y todo ya
  estaba listo (0 s de espera). Por eso el tiempo exacto no quedó medido: el clúster se recuperó en menos de unos
  3 minutos. En ese `resumen.md` los tiempos aparecen como `0 s0` por un error de formato del script, ya corregido;
  el valor es 0 s.
- **Sin intervención manual:** **[CONFIRMAR]** que nadie ejecutó un comando correctivo entre el reinicio y la
  verificación.

### NodePort por las dos IPs

Con `externalTrafficPolicy: Cluster`, cada IP respondió con pods de los dos nodos. Conteo de las respuestas de
`07-http.txt` (6 peticiones por IP):

| Corrida | `10.77.0.10:30080` | `10.77.0.11:30080` |
|---|---|---|
| Despliegue | cp 3, worker1 3 | cp 2, worker1 4 |
| Antes del reinicio | cp 2, worker1 4 | cp 2, worker1 4 |
| Después del reinicio | cp 4, worker1 2 | cp 4, worker1 2 |
