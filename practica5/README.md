# Práctica 5 — Ticketera: entrega de software

Integración y entrega continua con Jenkins, Helm y Kubernetes. Software Avanzado, grupo 23, diciembre de 2026.

## Índice

1. [Introducción](#introducción)
2. [Servicios](#servicios)
3. [Diagrama del pipeline](#diagrama-del-pipeline)
4. [Diagrama de despliegue](#diagrama-de-despliegue)
5. [Demostraciones y evidencia](#demostraciones-y-evidencia)
6. [Matriz de decisiones técnicas](#matriz-de-decisiones-técnicas)
7. [Cómo levantarlo](#cómo-levantarlo)
8. [Troubleshooting](#troubleshooting)
9. [Documentos](#documentos)
10. [Conclusiones](#conclusiones)

## Introducción

Una ticketera cambia todo el tiempo, y un despliegue hecho a mano puede dejar la venta caída. Esta práctica convierte ese proceso en un pipeline: cada cambio se compila, se prueba, se empaqueta, se escanea y se despliega siempre con los mismos pasos, y un despliegue defectuoso se revierte solo.

Jenkins corre en un clúster local de kind y levanta un pod agente por ejecución. La rama `develop` despliega sola en `staging`; la rama `main` espera una aprobación y despliega en `produccion`.

## Servicios

| | Inventario | Pagos |
|---|---|---|
| Lenguaje | Java 21, Spring Boot | Go |
| Puerto gRPC | 9090 | 9090 |
| Salud que exige la base | `readiness` | `ticketera.v1.PagosService` |
| Pruebas unitarias | 280 | 141 |
| Pruebas de integración con PostgreSQL real | 104 | 33 |

Los dos vienen de la fase 2 del proyecto sin cambios en su lógica. Dependencias, comandos y cambios: [servicios/README.md](servicios/README.md).

## Diagrama del pipeline

![Diagrama del pipeline](docs/diagramas/pipeline.png)

Fuente editable: [docs/diagramas/pipeline.drawio](docs/diagramas/pipeline.drawio). Etapas, detección de cambios y límites: [docs/pipeline.md](docs/pipeline.md).

| Rama | Ambiente | Aprobación |
|---|---|---|
| `develop` | `staging` | No |
| `main` | `produccion` | Sí, hasta 30 minutos de espera |

## Diagrama de despliegue

![Diagrama de despliegue](docs/diagramas/despliegue.png)

Fuente editable: [docs/diagramas/despliegue.drawio](docs/diagramas/despliegue.drawio). Namespaces, permisos y chart: [docs/plataforma.md](docs/plataforma.md).

## Demostraciones y evidencia

| Demostración | Estado |
|---|---|
| 1. Un cambio en `develop` llega solo a staging | Hecha en Jenkins: `develop` #10, staging de la revisión 4 a la 5 |
| 2. Un merge a `main` llega a producción con aprobación | Hecha en Jenkins: `main` #4, producción de la revisión 3 a la 4 con aprobación |
| 3. Una prueba rota detiene el pipeline | Hecha en Jenkins: `develop` #6, falla una prueba y se omiten las etapas siguientes |
| 4. Una imagen que no pasa la readiness se revierte sola | Hecha en Jenkins: `develop` #8 y `main` #2, rollback automático en staging y en producción |
| 5. Rollback manual | Hecha: `helm rollback` en producción de la revisión 5 a la 6 (`Rollback to 4`) |

Pasos y resultados: [docs/demostraciones.md](docs/demostraciones.md).

Ensayos ya hechos, que no reemplazan la evidencia de Jenkins:

- [Pruebas de los servicios, 21/12](docs/evidencias/pruebas-servicios-20261221.md)
- [Kaniko y Trivy, 21/12](docs/evidencias/ensayo-imagenes-20261221.md)
- [Plataforma, permisos y rollback, 20/12](docs/evidencias/ensayo-plataforma-20261220.md)

## Matriz de decisiones técnicas

- **El commit y no `latest`:** cada pod se puede rastrear hasta su código, y volver a una revisión anterior cambia de verdad la imagen que corre. Además se despliega por digest, porque un tag se podría volver a publicar.
- **`--atomic`:** revierte el release si los pods nuevos no llegan a estar listos. No basta si el smoke falla después, si una migración cambió los datos o si el agente muere a mitad del upgrade.

La matriz completa, con lo que hace el grupo en cada caso: [docs/decisiones.md](docs/decisiones.md).

## Cómo levantarlo

Los pasos completos están en [docs/plataforma.md](docs/plataforma.md#3-instalación-paso-a-paso). En resumen, desde esta carpeta y con las credenciales en `~/.config/ticketera-p5/credenciales.env`:

```bash
scripts/crear-cluster.sh
scripts/cargar-credenciales.sh
scripts/instalar-jenkins.sh
scripts/preparar-ambientes.sh
```

## Troubleshooting

| Falla | Primera señal | Dónde está la solución |
|---|---|---|
| Credencial borrada | `Could not find credentials entry with ID ...` | [Runbook](docs/runbook-plataforma.md) |
| Pod agente eliminado | Build `ABORTED`, `Agent ... was deleted` | [Runbook](docs/runbook-plataforma.md) |
| Permisos retirados a la ServiceAccount | `secrets is forbidden` | [Runbook](docs/runbook-plataforma.md) |
| Tag inexistente en los values | `ImagePullBackOff` | [Runbook](docs/runbook-plataforma.md) |
| Jenkinsfile roto | Error de `WorkflowScript` antes de la primera etapa | [Pipeline, sección 11](docs/pipeline.md#11-fallas-comunes) |

## Documentos

| Documento | Contenido |
|---|---|
| [servicios/README.md](servicios/README.md) | Servicios, contratos, pruebas y cambios respecto de la fase 2 |
| [docs/pipeline.md](docs/pipeline.md) | Pipeline por etapas |
| [docs/plataforma.md](docs/plataforma.md) | Clúster, Jenkins, permisos y chart |
| [docs/runbook-plataforma.md](docs/runbook-plataforma.md) | Diagnóstico y recuperación |
| [docs/demostraciones.md](docs/demostraciones.md) | Guion y resultado de las demostraciones |
| [docs/decisiones.md](docs/decisiones.md) | Matriz de decisiones técnicas |
| [docs/acuerdos.md](docs/acuerdos.md) | Contrato entre los tres paquetes |
| [docs/checklist-entrega.md](docs/checklist-entrega.md) | Lo que falta para entregar |

## Conclusiones

- **Una etapa en verde no siempre probó algo.** Las pruebas de integración de Inventario se omitían en un agente sin Docker sin que nada fallara. Hay que mirar cuántas pruebas corrieron, no solo el color.
- **Revertir el release no es revertir el sistema.** `--atomic` cuida los manifiestos mientras dura el upgrade; el smoke, los datos y un agente que muere necesitan su propia respuesta.
- **La continuidad la da el RollingUpdate, no el rollback.** Con `maxUnavailable: 0`, una imagen que nunca está lista no retira ninguna réplica sana. En el ensayo del 20/12 se respondieron 478 de 478 llamadas durante un despliegue fallido.
- **El mismo commit puede dejar de pasar.** La base de Trivy cambia todos los días, así que el pipeline completo se corre otra vez antes de la calificación.
