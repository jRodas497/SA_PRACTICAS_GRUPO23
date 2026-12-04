# Entorno local del Catálogo

Este Compose solo prepara PostgreSQL y Keycloak para desarrollo. No sustituye
el Compose de entrega que deberá incluir Catálogo y Reportes.

## Preparación

Desde esta carpeta:

```bash
cp .env.example .env
```

Completar `DB_PASSWORD`, `KC_ADMIN_PASSWORD` y `DEV_USER_PASSWORD` en `.env` con
valores locales. No versionar ese archivo. Compose rechaza valores obligatorios
vacíos antes de crear contenedores.

```bash
docker compose config --quiet
docker compose up -d
docker compose ps
```

Keycloak: http://localhost:18080/admin. El usuario administrador es
`KC_ADMIN_USER` y su contraseña es `KC_ADMIN_PASSWORD`.
El issuer del realm es `http://localhost:18080/realms/ticketera`.
`KC_HTTP_PORT` permite cambiar el puerto; también cambia el hostname público
que Keycloak usa como issuer. El puerto interno del contenedor sigue siendo 8080.
La publicación se limita a la interfaz local de la computadora.
Si ya hay otro Keycloak usando 18080, detener ese entorno antes de iniciar este.

El realm de desarrollo importa `comprador1`, `organizador1`, `admin1` y
`sinrol1`, con la contraseña indicada por `DEV_USER_PASSWORD`. El cliente
`catalogo-dev-cli` usa Direct Access Grants exclusivamente para pruebas locales;
no implementa el cliente público PKCE exigido para la entrega.

Ambos contenedores usan `restart: unless-stopped`: Docker los reinicia tras
una caída o reinicio del daemon, salvo que se hayan detenido manualmente.
Docker debe estar configurado para iniciar con el sistema.

## Datos y apagado

```bash
docker compose stop     # detener conservando contenedores y datos
docker compose up -d    # volver a iniciar
docker compose down     # eliminar contenedores conservando el volumen PostgreSQL
```

PostgreSQL conserva sus datos en `pgdata`. Este Keycloak de desarrollo usa
su almacenamiento interno sin volumen: `down` elimina sus cambios manuales;
al recrearlo se importa de nuevo el JSON. `stop` conserva su contenedor.

`docker compose down -v` también elimina los datos de PostgreSQL. Usarlo solo
cuando se quiera reiniciar la base desde cero.

No ejecutar `docker compose config` sin `--quiet` al compartir resultados:
la salida completa contiene las variables de entorno resueltas.
