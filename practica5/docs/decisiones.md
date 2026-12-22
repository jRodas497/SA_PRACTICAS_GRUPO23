# Práctica 5: matriz de decisiones técnicas

## 1. ¿Por qué se etiqueta la imagen con el commit y no con `latest`?

| Criterio | Hash corto del commit | `latest` |
|---|---|---|
| Trazabilidad | `helm history` muestra `commit <tag>`: de un pod se llega al código exacto | No dice qué código corre |
| Rollback | La revisión anterior de Helm apunta a otra imagen, así que volver cambia de verdad lo que corre | Las dos revisiones dicen `latest`: el manifiesto no cambia y volver no restaura la imagen anterior |
| Despliegue | Un tag nuevo cambia el Deployment y dispara el RollingUpdate | Con el mismo tag, Kubernetes no ve ningún cambio |
| Réplicas iguales | Todas usan la misma imagen | Dos nodos pueden tener dos imágenes distintas con el mismo nombre |
| Reproducibilidad | Se puede volver a probar o escanear la imagen de cualquier commit | Solo existe la última |

**El tag solo no garantiza que la imagen no cambie.** Un registro permite volver a publicar un tag. La inmutabilidad es una regla del pipeline, no del registro:

- si el tag ya existe, no se reconstruye ni se vuelve a publicar;
- Helm despliega `imagen:tag@sha256:...`, con el mismo digest que escaneó Trivy, y eso sí es inmutable;
- el chart rechaza `latest` y un tag vacío.

## 2. ¿Qué hace `--atomic` y en qué casos no basta para proteger producción?

`helm upgrade --install --atomic --wait --timeout 5m` aplica la revisión nueva, espera a que los pods estén listos y, si no lo logran a tiempo, vuelve a la revisión anterior. En una primera instalación fallida desinstala el release. En Helm 4, `--atomic` es un alias de `--rollback-on-failure`.

Mientras espera, producción sigue respondiendo por `maxUnavailable: 0`: ningún pod viejo se retira hasta que uno nuevo está listo. Son dos protecciones distintas: el RollingUpdate mantiene el servicio y `--atomic` limpia el release.

| Caso que `--atomic` no cubre | Por qué | Qué hace el grupo |
|---|---|---|
| El smoke falla después del upgrade | Para Helm el despliegue ya terminó bien y la revisión quedó `deployed` | El pipeline corre `helm rollback` a la última revisión sana y repite el smoke; en una primera instalación, `helm uninstall` |
| Una migración cambió la base | Helm restaura manifiestos, no datos | Migraciones compatibles con la versión anterior: primero se agrega, y se borra en una entrega posterior |
| El agente muere durante el upgrade | El rollback lo hace el cliente de Helm, que murió con el pod; el release queda en `pending-upgrade` | `helm rollback <servicio> <revisión sana> -n <ambiente> --wait` y repetir el build |
| La readiness pasa pero el servicio responde mal | Helm solo mira que el pod esté listo | Pruebas antes de construir la imagen, y smoke después de desplegar |
| La falla aparece más tarde, con carga | `--atomic` termina con el despliegue | `helm history` y rollback manual |
| La revisión anterior también está mal | Vuelve a la anterior, sea cual sea | Se elige la revisión a mano |
| Cambió algo fuera del release (un Secret, la base) | No pertenece a esa revisión de Helm | Se corrige desde su propia fuente |

## 3. Otras decisiones

| Decisión | Alternativa descartada | Motivo |
|---|---|---|
| Inventario (Java) y Pagos (Go) | Catálogo y Notificaciones, el ejemplo del enunciado | Son servicios gRPC independientes de la fase 2, en dos lenguajes permitidos, y ya tenían pruebas y health check |
| PostgreSQL como contenedor del pod agente | Testcontainers en Jenkins | Testcontainers necesita un Docker daemon, que el agente no tiene |
| Las pruebas eligen la base con una variable | Dos juegos de pruebas | El mismo código corre en Jenkins y en el equipo de cada integrante |
| Readiness que consulta la base; liveness que no | Una sola sonda | Si cae la base, el pod sale del Service pero no se reinicia en bucle |
| Imagen final distroless | Debian o Alpine completos | Sin shell ni gestor de paquetes, y menos vulnerabilidades que revisar |
| Trivy bloquea solo por CRITICAL | Bloquear también por HIGH | Es lo que pide el enunciado; las HIGH quedan en el reporte |
