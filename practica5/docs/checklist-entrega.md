# Práctica 5: lista de entrega

Límite: jueves 24 de diciembre de 2026, 23:59, por UEDI.

## Código y pipeline

- [x] Dos servicios gRPC en lenguajes distintos, con pruebas unitarias, de integración y health check
- [x] Dockerfile multi-stage de los dos servicios
- [x] Jenkinsfile, chart con values por ambiente, values de Jenkins y RBAC
- [ ] Una ejecución completa en verde de `develop` y otra de `main` en Jenkins
- [ ] `INTEGRACION_EXIGIR_EJECUCION` en `1` en el Jenkinsfile, para que omitir toda la integración sea una falla
- [ ] Paquetes de GHCR visibles para el clúster (públicos o con `imagePullSecret`)

## Documento

- [x] Índice, introducción, diagramas con su fuente `.drawio`, matriz de decisiones y conclusiones
- [ ] Las tablas de [demostraciones.md](demostraciones.md) llenas, sin ningún «Pendiente»
- [ ] Capturas de Jenkins, revisadas para que no muestren credenciales

## Historial

- [ ] Pull Requests aprobados hacia `develop` y de `develop` a `main`
- [ ] Historial de ejecuciones de Jenkins conservado para la calificación
- [ ] Tag `v1.0.0`. El repositorio usa `practica2-v1.0.0` a `practica4-v1.0.0`; confirmar con el auxiliar el nombre y el repositorio, y no mover ningún tag existente
- [ ] Auxiliar agregado como colaborador
- [ ] Repositorio de entrega `SA_PRACTICA5_GRUPO23`, si el auxiliar confirma que va aparte

## Calificación (26 a 28 de diciembre)

- [ ] Fecha y modalidad confirmadas, y los tres integrantes presentes
- [ ] Equipo elegido, con 8 GB de RAM libres y el clúster arriba
- [ ] Pipeline completo la víspera y esa misma mañana: la base de Trivy cambia todos los días
- [ ] Token de `kubeconfig-despliegue` vigente (dura 30 días)
- [ ] Cada integrante recuperó al menos una vez las cinco fallas del troubleshooting

## Preguntas para practicar

1. ¿Qué diferencia hay entre un Multibranch Pipeline y un Pipeline normal?
2. ¿Por qué Kaniko no necesita Docker, y por qué montar el socket de Docker sería un problema?
3. ¿Qué pasa si se borra la credencial `registro-imagenes` a mitad de un build?
4. ¿Qué puede hacer `jenkins-despliegue` y qué no? ¿Cómo se comprueba?
5. ¿Qué diferencia hay entre un tag y un digest?
6. ¿Qué pasa con los usuarios mientras `--atomic` espera a una imagen que nunca está lista?
7. ¿Por qué un smoke fallido necesita un `helm rollback` aparte?
8. ¿Por qué la liveness no consulta la base?
9. ¿Qué queda en `helm history` después de un rollback?
10. ¿Por qué un commit que solo cambia un `.md` no despliega nada?
