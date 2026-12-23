# Práctica 5: demostraciones

Guion de las demostraciones y registro de su resultado. Cada tabla de resultado se llena con datos de una ejecución real de Jenkins; hasta entonces dice **Pendiente**.

## Antes de empezar

1. Clúster, Jenkins, credenciales y bases de datos arriba, como indica [plataforma.md](plataforma.md).
2. Una ejecución correcta de `develop` y otra de `main`, para que los dos ambientes tengan una revisión sana a la cual volver.
3. Desde `practica5/`, comprobar que el tráfico llega: `scripts/demo/trafico.sh pagos produccion 20`.

| Script | Qué hace |
|---|---|
| `scripts/demo/capturar.sh ETIQUETA SERVICIO AMBIENTE` | Guarda hora, revisiones de Helm, imagen con digest, pods y eventos en `docs/evidencias/demos/` |
| `scripts/demo/trafico.sh SERVICIO AMBIENTE [SEGUNDOS]` | Llama al servicio desde un pod del clúster cada 0,2 s y cuenta las llamadas sin respuesta |

Además, de cada ejecución se guarda el artefacto `evidencia.json` de Jenkins y una captura de sus etapas, sin credenciales a la vista.

## 1. Un cambio en develop llega solo a staging

1. `scripts/demo/capturar.sh 1-antes pagos staging`
2. En una rama, cambiar algo pequeño de `servicios/pagos/`, abrir un Pull Request a `develop` y aprobarlo.
3. Esperar a que Jenkins detecte el commit (hasta un minuto) sin tocar nada.
4. `scripts/demo/capturar.sh 1-despues pagos staging`

**Esperado:** la detección marca solo `pagos`; pasan pruebas, imagen, Trivy, Helm y smoke. En staging hay una revisión nueva con `commit <tag>`, y producción no cambia.

| Dato | Resultado |
|---|---|
| Fecha y hora, build | 22/12/2026 20:21 (hora de Guatemala), `develop #10` |
| Commit, tag y digest | Commit `efd2589`, tag `efd2589`, digest `sha256:be02a96c77741ccdea87e1e5b8f83dacd05f5fe069e341e6184a16a0448621c7` |
| Revisión previa y nueva | Staging pasó de la revisión 4 (`aad8b6e`) a la 5 (`commit efd2589`). Producción siguió en la revisión 3 |
| Servicios procesados | Solo `pagos` |
| Smoke | `SERVING`; el despliegue terminó en verde (10 s) |

## 2. Un merge a main llega a producción con aprobación

1. `scripts/demo/capturar.sh 2-antes pagos produccion`
2. Pull Request de `develop` a `main`, aprobado y con merge.
3. Comprobar que el build se detiene en **Aprobación** y que `helm history pagos -n produccion` todavía no cambia.
4. En otra terminal, `scripts/demo/trafico.sh pagos produccion 300`, y aprobar.
5. `scripts/demo/capturar.sh 2-despues pagos produccion`

**Esperado:** nada llega a producción antes de aprobar; después hay una revisión nueva y ninguna llamada sin respuesta.

| Dato | Resultado |
|---|---|
| Fecha y hora, build | 22/12/2026 20:48 (hora de Guatemala), `main #4` |
| Commit, tag y digest | Commit `6e12046`, tag `6e12046`, digest `sha256:6f9345b4fd0c8ac2067a362b45fe5f6c47f7a28592b3e133f295e749b2cd0b75` |
| Quién aprobó y cuándo | Jenkins Admin, alrededor de las 21:10 (hora de Guatemala), tras 15 min 50 s de espera |
| Revisión previa y nueva | Producción pasó de la revisión 3 (`Rollback to 1`) a la 4 (`commit 6e12046`) |
| Llamadas, y cuántas sin respuesta | 1431 llamadas, 1431 respondidas, 0 sin respuesta |

## 3. Una prueba rota detiene el pipeline

1. `scripts/demo/capturar.sh 3-antes pagos staging`
2. Crear `servicios/pagos/internal/dominio/rota_test.go` y llevarlo a `develop`:

   ```go
   package dominio

   import "testing"

   func TestRotaAProposito(t *testing.T) { t.Fatal("falla de ensayo") }
   ```

3. `scripts/demo/capturar.sh 3-despues pagos staging`
4. Revertir el commit con otro Pull Request.

**Esperado:** falla **Pruebas unitarias**, Jenkins muestra `TestRotaAProposito` en el reporte JUnit y las etapas Imagen y Despliegue se omiten. No hay un tag nuevo en el registro ni una revisión nueva en staging.

Ensayo local del 21/12/2026 con el mismo script que usa Jenkins: código 1, 142 pruebas y 1 falla en el JUnit ([detalle](evidencias/pruebas-servicios-20261221.md)).

| Dato | Resultado |
|---|---|
| Fecha y hora, build | 22/12/2026 17:38 (hora de Guatemala), `develop #6` |
| Commit | `94f99eb` (la prueba rota entró en `03b02f6`) |
| Etapa que falló y etapas omitidas | Falló Pruebas unitarias (`TestRotaAProposito`, 142 pruebas, 1 falla). Se omitieron integración, validación del chart, imagen, escaneo, aprobación y despliegue |
| Revisión de staging, antes y después | Revisión 2 (`aad8b6e`) en ambos casos, con el mismo digest |

## 4. Una imagen que no pasa la readiness se revierte sola

El defecto tiene que estar en la imagen y no en el código, porque una prueba lo detendría antes. Se agrega esta línea a la etapa final de `servicios/pagos/Dockerfile`, antes de `USER`:

```dockerfile
ENV PGSSLMODE=require
```

Pagos exige entonces TLS a PostgreSQL, que en el clúster no lo ofrece. El proceso arranca y la liveness responde `SERVING`, pero la readiness queda en `NOT_SERVING`. Se comprobó en local con el binario del servicio.

1. Llevar el cambio a `develop`. Staging lo rechaza y se revierte solo.
2. `scripts/demo/capturar.sh 4-antes pagos produccion`
3. Pull Request a `main`. Antes de aprobar, `scripts/demo/trafico.sh pagos produccion 420` en otra terminal.
4. Aprobar y mirar `kubectl -n produccion get pods -w`: el pod nuevo se queda en `0/1` y los dos viejos siguen en `1/1`.
5. `scripts/demo/capturar.sh 4-despues pagos produccion`
6. Revertir el commit en `develop` y en `main`.

**Esperado:** el build termina en FAILURE. `helm history` muestra una revisión `failed` y otra `Rollback to N`. Producción conserva la imagen anterior y no hay llamadas sin respuesta.

| Dato | Resultado |
|---|---|
| Fecha y hora, build | Staging: 22/12/2026 18:22, `develop #8`. Producción: 22/12/2026 19:08, `main #2` (hora de Guatemala) |
| Commit y tag defectuosos | Staging: `4a27571`, digest `sha256:313658d207eba34ceea0811d494d392893d945335bc986e94de1c4ac0e58774c`. Producción: `d146aa2`, digest `sha256:17f820bf859a3939b15a5acdfaea91c2fe96b20a00d54ea39743a37cbe2da40c` |
| Revisión previa, fallida y de rollback | Staging: 2, 3 (`failed`), 4 (`Rollback to 2`). Producción: 1, 2 (`failed`), 3 (`Rollback to 1`) |
| Duración hasta el rollback | Staging: 2 min 7 s. Producción: 3 min 2 s |
| Llamadas, y cuántas sin respuesta | Producción: 2003 llamadas, 2003 respondidas, 0 sin respuesta |

## 5. Rollback manual

1. `helm history pagos -n produccion` y elegir una revisión que haya estado `deployed` (ahora `superseded`), nunca una `failed`.
2. `scripts/demo/capturar.sh 5-antes pagos produccion`
3. En otra terminal, `scripts/demo/trafico.sh pagos produccion 90`.
4. `helm rollback pagos <revisión> -n produccion --wait`
5. `scripts/demo/capturar.sh 5-despues pagos produccion`
6. Volver a la revisión que estaba activa al empezar.

**Esperado:** una revisión nueva `Rollback to N`, la imagen de la revisión elegida y el servicio en `SERVING`.

| Dato | Resultado |
|---|---|
| Fecha y hora | 22/12/2026 23:31 (hora de Guatemala) |
| Antes y después | Revisión 5 (`529c703`) a la revisión 6, `Rollback to 4`, con imagen `6e12046`. Después se volvió con `helm rollback pagos 5` a la revisión 7 |
| Llamadas, y cuántas sin respuesta | 429 llamadas, 429 respondidas, 0 sin respuesta |

## 6. Detección de cambios

| Cambio | Servicios esperados | Resultado |
|---|---|---|
| Solo `servicios/pagos/` | `pagos` | Build #10 de `develop`: la lista de afectados trae solo `pagos` (cambió su código, `servicios/pagos/Dockerfile`). Se construyó y desplegó solo ese servicio en staging |
| Solo `servicios/inventario/` | `inventario` | Build #15 de `develop`: la lista de afectados trae solo `inventario` (cambió su código, `servicios/inventario/Dockerfile`). `pagos` no aparece |
| `proto/comun.proto` | los dos | Ensayo local con el mismo `detectar-cambios.sh` en una rama que no se subió: afectó a `inventario` y a `pagos`, los dos por ruta compartida. Salida en `evidencias/demos/6-ensayo-deteccion-local.txt` |
| Solo archivos `.md` | ninguno | Build #16 de `develop`, que solo trajo archivos de `practica5/docs/`: la lista de afectados quedó vacía y no se construyó ni se desplegó nada. En el ensayo local, cambiar `proto/README.md` también dio ninguno |

Las filas 1, 2 y 4 salen de builds reales de Jenkins. La fila 3 se probó solo en local para no dejar un cambio de prueba en `proto/comun.proto`.

## Después de cada demostración

- **Un commit revertido no vuelve a desplegar nada, y es correcto.** La detección compara con el último build exitoso: si el código volvió a ser el mismo, no hay cambios. `--atomic` ya dejó corriendo la versión sana.
- Dejar los dos ambientes en una revisión sana antes de seguir con la siguiente.
- No dejar en `develop` ni en `main` la prueba rota ni la línea `PGSSLMODE`.
