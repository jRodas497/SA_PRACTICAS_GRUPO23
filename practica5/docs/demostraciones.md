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
| Fecha y hora, build | Pendiente |
| Commit, tag y digest | Pendiente |
| Revisión previa y nueva | Pendiente |
| Servicios procesados | Pendiente |
| Smoke | Pendiente |

## 2. Un merge a main llega a producción con aprobación

1. `scripts/demo/capturar.sh 2-antes pagos produccion`
2. Pull Request de `develop` a `main`, aprobado y con merge.
3. Comprobar que el build se detiene en **Aprobación** y que `helm history pagos -n produccion` todavía no cambia.
4. En otra terminal, `scripts/demo/trafico.sh pagos produccion 300`, y aprobar.
5. `scripts/demo/capturar.sh 2-despues pagos produccion`

**Esperado:** nada llega a producción antes de aprobar; después hay una revisión nueva y ninguna llamada sin respuesta.

| Dato | Resultado |
|---|---|
| Fecha y hora, build | Pendiente |
| Commit, tag y digest | Pendiente |
| Quién aprobó y cuándo | Pendiente |
| Revisión previa y nueva | Pendiente |
| Llamadas, y cuántas sin respuesta | Pendiente |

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
| Fecha y hora, build | Pendiente |
| Commit | Pendiente |
| Etapa que falló y etapas omitidas | Pendiente |
| Revisión de staging, antes y después | Pendiente |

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
| Fecha y hora, build | Pendiente |
| Commit y tag defectuosos | Pendiente |
| Revisión previa, fallida y de rollback | Pendiente |
| Duración hasta el rollback | Pendiente |
| Llamadas, y cuántas sin respuesta | Pendiente |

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
| Fecha y hora | Pendiente |
| Revisión de partida, elegida y nueva | Pendiente |
| Llamadas, y cuántas sin respuesta | Pendiente |

## 6. Detección de cambios

| Cambio | Servicios esperados | Resultado en Jenkins |
|---|---|---|
| Solo `servicios/pagos/` | `pagos` | Pendiente |
| Solo `servicios/inventario/` | `inventario` | Pendiente |
| `proto/comun.proto` | los dos | Pendiente |
| Solo archivos `.md` | ninguno | Pendiente |

## Después de cada demostración

- **Un commit revertido no vuelve a desplegar nada, y es correcto.** La detección compara con el último build exitoso: si el código volvió a ser el mismo, no hay cambios. `--atomic` ya dejó corriendo la versión sana.
- Dejar los dos ambientes en una revisión sana antes de seguir con la siguiente.
- No dejar en `develop` ni en `main` la prueba rota ni la línea `PGSSLMODE`.
