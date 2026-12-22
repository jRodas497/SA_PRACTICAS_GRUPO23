#!/bin/sh
set -u
PR_DIR=$(cd "$(dirname "$0")" && pwd)
. "$PR_DIR/lib-pruebas.sh"

SCRIPTS=$PR_DIR/../scripts
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
D1=sha256:1111111111111111111111111111111111111111111111111111111111111111
D2=sha256:2222222222222222222222222222222222222222222222222222222222222222

# nuevo_caso crea una carpeta de simulación vacía con kubeconfig, estado de imagen y PATH con los stubs
nuevo_caso() {
    CASO=$TMP/$1
    rm -rf "$CASO"
    mkdir -p "$CASO/stub" "$CASO/salida/estado" "$CASO/bin"
    cp "$PR_DIR/fixtures/stubs/"* "$CASO/bin/"
    printf 'ok' >"$CASO/stub/registro.modo"
    printf '%s' "$D1" >"$CASO/stub/registro.digest"
    printf 'ok' >"$CASO/stub/smoke.modo"
    printf 'apiVersion: v1\nclusters:\n- cluster:\n    server: https://kubernetes.default.svc\n  name: k\nusers:\n- name: u\n  user:\n    token: TOKEN-SECRETO-DE-PRUEBA\n' >"$CASO/kubeconfig"
    printf 'IMAGEN=registro.prueba/cuenta/ticketera-pagos\nDIGEST=%s\n' "$D1" >"$CASO/salida/estado/pagos.env"
}

# correr ejecuta un script del pipeline con los stubs delante en el PATH y el estado del caso actual
correr() {
    (
        PATH=$CASO/bin:$PATH STUB_DIR=$CASO/stub P5_RAIZ=$TMP P5_MAPA=$PR_DIR/../mapa-servicios.txt P5_SALIDA=$CASO/salida \
            REGISTRO=registro.prueba/cuenta TAG=abc1234 KUBECONFIG=$CASO/kubeconfig SMOKE_INTENTOS=2 SMOKE_PAUSA=0 \
            "$@"
    ) >"$CASO/log.txt" 2>&1
}

# estado imprime una clave del estado de pagos del caso actual
estado() {
    sed -n "s/^$1=//p" "$CASO/salida/estado/pagos.env" | tail -n 1
}

# llamadas imprime las llamadas registradas por los stubs
llamadas() {
    cat "$CASO/stub/llamadas.log" 2>/dev/null
}

# consultar pregunta al registro simulado por el digest del tag abc1234 de la ruta recibida
consultar() {
    (
        export PATH="$CASO/bin:$PATH" STUB_DIR="$CASO/stub" P5_RAIZ="$TMP" P5_SALIDA="$CASO/salida"
        . "$SCRIPTS/lib-comun.sh"
        consultar_digest registro.prueba "$1" abc1234
    )
}

# flujo repite el orden de la etapa de entrega del Jenkinsfile: desplegar, smoke y, si falla, rollback y nuevo smoke
flujo() {
    correr sh "$SCRIPTS/desplegar.sh" pagos staging || return 1
    if ! correr sh "$SCRIPTS/smoke.sh" pagos staging; then
        cp "$CASO/log.txt" "$CASO/log-smoke.txt"
        correr sh "$SCRIPTS/rollback.sh" automatico pagos staging
        correr sh "$SCRIPTS/smoke.sh" pagos staging SMOKE_ROLLBACK
        return 1
    fi
    return 0
}

HISTORIAL_ANTES='[{"revision":1,"updated":"2026-12-21T10:00:00Z","status":"deployed","chart":"ticketera-servicio-1.0.0","app_version":"1.0.0","description":"commit 1111111"}]'
HISTORIAL_DESPUES='[{"revision":1,"updated":"2026-12-21T10:00:00Z","status":"superseded","chart":"ticketera-servicio-1.0.0","app_version":"1.0.0","description":"commit 1111111"},{"revision":2,"updated":"2026-12-21T11:00:00Z","status":"deployed","chart":"ticketera-servicio-1.0.0","app_version":"1.0.0","description":"commit abc1234"}]'
HISTORIAL_ROLLBACK='[{"revision":1,"status":"superseded","description":"commit 1111111"},{"revision":2,"status":"superseded","description":"commit abc1234"},{"revision":3,"status":"deployed","description":"Rollback to 1"}]'

printf '1. lectura del historial de Helm (compacto, bonito, otro orden, llaves dentro del texto)\n'
BONITO='[
  {
    "revision": 1,
    "updated": "2026-12-21T10:00:00Z",
    "status": "superseded",
    "chart": "x-1.0.0",
    "app_version": "1.0.0",
    "description": "Upgrade \"pagos\" failed: {resource} not ready, [x]"
  },
  {
    "description" : "commit 222" ,
    "status" : "deployed" ,
    "revision" : 12
  }
]'
. "$SCRIPTS/lib-comun.sh"
afirmar_igual "compacto: revisión sana" "1" "$(printf '%s' "$HISTORIAL_ANTES" | historial_tsv | revision_sana)"
afirmar_igual "compacto: dos revisiones, la sana es la 2" "2" "$(printf '%s' "$HISTORIAL_DESPUES" | historial_tsv | revision_sana)"
afirmar_igual "bonito y con otro orden: la sana es la 12" "12" "$(printf '%s' "$BONITO" | historial_tsv | revision_sana)"
afirmar_contiene "la descripción con comillas y llaves se conserva" 'failed: {resource} not ready, [x]' "$(printf '%s' "$BONITO" | historial_tsv)"
afirmar_igual "sin deployed no hay revisión sana" "" "$(printf '%s' '[{"revision":3,"status":"failed","description":"x"}]' | historial_tsv | revision_sana)"
afirmar_igual "arreglo vacío" "" "$(printf '[]' | historial_tsv | revision_sana)"

printf '2. éxito con revisión previa\n'
nuevo_caso exito
printf '%s' "$HISTORIAL_ANTES" >"$CASO/stub/antes.json"
printf '%s' "$HISTORIAL_DESPUES" >"$CASO/stub/despues.json"
flujo
afirmar_codigo "el flujo termina bien" 0 $?
afirmar_igual "revisión previa 1" "1" "$(estado REVISION_PREVIA)"
afirmar_igual "revisión nueva 2" "2" "$(estado REVISION_NUEVA)"
afirmar_igual "descripción de la revisión" "commit abc1234" "$(estado DESCRIPCION)"
afirmar_igual "smoke ok" "ok" "$(estado SMOKE_RESULTADO)"
afirmar_contiene "upgrade con --atomic, --wait y el tag" "--atomic --wait --timeout 5m" "$(llamadas)"
afirmar_contiene "el tag va con --set-string" "--set-string imagen.tag=abc1234" "$(llamadas)"
afirmar_contiene "el digest va con --set-string" "--set-string imagen.digest=$D1" "$(llamadas)"
afirmar_contiene "el repositorio va explícito" "--set-string imagen.repositorio=registro.prueba/cuenta/ticketera-pagos" "$(llamadas)"
afirmar_contiene "la descripción lleva el commit" "--description commit abc1234" "$(llamadas)"
afirmar_contiene "usa los values del ambiente" "values-staging.yaml" "$(llamadas)"
afirmar_contiene "valida antes de desplegar" "helm lint --strict" "$(llamadas)"
afirmar_no_contiene "no hay rollback en el éxito" "helm rollback" "$(llamadas)"
afirmar_contiene "el smoke llama al health check" "grpc.health.v1.Health/Check" "$(llamadas)"
afirmar_contiene "el smoke usa el servicio de Pagos" '{"service":"ticketera.v1.PagosService"}' "$(llamadas)"
afirmar_contiene "el smoke apunta al servicio del ambiente" "pagos.staging.svc.cluster.local:9090" "$(llamadas)"
afirmar_no_contiene "el token del kubeconfig no aparece en el log" "TOKEN-SECRETO-DE-PRUEBA" "$(cat "$CASO/log.txt" "$CASO/stub/llamadas.log")"
afirmar_igual "curl no recibe nada por argumentos más allá de --config -" "curl --config -" "$(grep '^curl' "$CASO/stub/llamadas.log" | sort -u)"

printf '3. smoke fallido con revisión previa: rollback y FAILURE\n'
nuevo_caso smoke-con-previa
printf '%s' "$HISTORIAL_ANTES" >"$CASO/stub/antes.json"
printf '%s' "$HISTORIAL_DESPUES" >"$CASO/stub/despues.json"
printf '%s' "$HISTORIAL_ROLLBACK" >"$CASO/stub/rollback.json"
printf 'ok-tras-rollback' >"$CASO/stub/smoke.modo"
flujo
afirmar_codigo "el flujo termina en falla" 1 $?
afirmar_contiene "se hizo helm rollback a la revisión 1" "helm rollback pagos 1 -n staging --wait" "$(llamadas)"
afirmar_no_contiene "no se desinstala" "helm uninstall" "$(llamadas)"
afirmar_igual "el rollback queda registrado" "revision" "$(estado ROLLBACK)"
afirmar_igual "revisión de vuelta" "1" "$(estado ROLLBACK_REVISION)"
afirmar_igual "revisión activa tras el rollback" "3" "$(estado ROLLBACK_REVISION_NUEVA)"
afirmar_igual "el smoke del upgrade quedó en falla" "falla" "$(estado SMOKE_RESULTADO)"
afirmar_igual "el smoke posterior al rollback responde bien" "ok" "$(estado SMOKE_ROLLBACK_RESULTADO)"

printf '4. smoke fallido en primera instalación: uninstall sin hablar de rollback\n'
nuevo_caso smoke-primera
printf '%s' "$HISTORIAL_DESPUES" >"$CASO/stub/despues.json"
printf 'ok-tras-rollback' >"$CASO/stub/smoke.modo"
flujo
afirmar_codigo "el flujo termina en falla" 1 $?
afirmar_igual "se marcó primera instalación" "si" "$(estado PRIMERA_INSTALACION)"
afirmar_igual "sin revisión previa" "" "$(estado REVISION_PREVIA)"
afirmar_contiene "se desinstaló" "helm uninstall pagos -n staging" "$(llamadas)"
afirmar_no_contiene "no hubo helm rollback" "helm rollback" "$(llamadas)"
afirmar_no_contiene "el log no habla de rollback" "rollback" "$(sed -n '/uninstall/,$p' "$CASO/log.txt" | head -3)"
afirmar_igual "acción registrada" "desinstalado" "$(estado ROLLBACK)"

printf '5. upgrade fallido\n'
nuevo_caso upgrade-falla
printf '%s' "$HISTORIAL_ANTES" >"$CASO/stub/antes.json"
touch "$CASO/stub/falla.upgrade"
flujo
afirmar_codigo "el flujo falla" 1 $?
afirmar_igual "despliegue marcado como falla" "falla" "$(estado DESPLIEGUE_RESULTADO)"
afirmar_contiene "el mensaje dice que --atomic ya revirtió" "--atomic ya revirtió" "$(cat "$CASO/log.txt")"
afirmar_no_contiene "no se corre el smoke" "grpcurl" "$(llamadas)"
afirmar_no_contiene "no se hace rollback manual encima" "helm rollback" "$(llamadas)"

printf '6. validaciones previas\n'
nuevo_caso kubeconfig-local
sed -i 's#https://kubernetes.default.svc#https://127.0.0.1:6443#' "$CASO/kubeconfig"
correr sh "$SCRIPTS/desplegar.sh" pagos staging
afirmar_codigo "kubeconfig a 127.0.0.1 falla" 1 $?
afirmar_contiene "el mensaje es claro" "no sirve desde un pod" "$(cat "$CASO/log.txt")"
afirmar_no_contiene "no se llamó a helm" "helm upgrade" "$(llamadas)"
nuevo_caso digest-distinto
printf '%s' "$D2" >"$CASO/stub/registro.digest"
correr sh "$SCRIPTS/desplegar.sh" pagos staging
afirmar_codigo "si el tag apunta a otro digest no se despliega" 1 $?
afirmar_contiene "el mensaje nombra los dos digests" "$D2" "$(cat "$CASO/log.txt")"
afirmar_no_contiene "no se llamó a helm upgrade" "helm upgrade" "$(llamadas)"
nuevo_caso ambiente-ajeno
correr sh "$SCRIPTS/desplegar.sh" pagos default
afirmar_codigo "otro namespace se rechaza" 1 $?
correr sh "$SCRIPTS/rollback.sh" automatico pagos kube-system
afirmar_codigo "el rollback tampoco toca otro namespace" 1 $?
nuevo_caso tag-latest
correr env TAG=latest sh "$SCRIPTS/desplegar.sh" pagos staging
afirmar_codigo "latest se rechaza" 1 $?
nuevo_caso lint-falla
printf '1' >"$CASO/stub/lint.codigo"
correr sh "$SCRIPTS/desplegar.sh" pagos staging
afirmar_codigo "si helm lint falla no se despliega" 1 $?
afirmar_no_contiene "no se llamó a helm upgrade" "helm upgrade" "$(llamadas)"
nuevo_caso sin-permiso
touch "$CASO/stub/sin-permiso"
correr sh "$SCRIPTS/desplegar.sh" pagos staging
afirmar_codigo "un error de permisos al leer el historial no se confunde con primera instalación" 1 $?
afirmar_no_contiene "no se llamó a helm upgrade" "helm upgrade" "$(llamadas)"

printf '7. smoke\n'
nuevo_caso smoke-no-serving
printf 'no-serving' >"$CASO/stub/smoke.modo"
correr sh "$SCRIPTS/smoke.sh" pagos staging
afirmar_codigo "NOT_SERVING no es éxito" 1 $?
afirmar_igual "se reintentó dos veces" "2" "$(estado SMOKE_INTENTOS)"
nuevo_caso smoke-sin-conexion
printf 'sin-conexion' >"$CASO/stub/smoke.modo"
correr sh "$SCRIPTS/smoke.sh" pagos staging
afirmar_codigo "sin conexión falla" 1 $?

printf '8. consulta al registro (curl simulado)\n'
nuevo_caso registro
afirmar_igual "tag existente devuelve su digest" "$D1" "$(consultar cuenta/ticketera-pagos 2>&1)"
printf '404' >"$CASO/stub/registro.modo"
consultar cuenta/x >/dev/null 2>&1
afirmar_codigo "404 significa que no existe (código 3)" 3 $?
printf '500' >"$CASO/stub/registro.modo"
consultar cuenta/x >/dev/null 2>&1
afirmar_codigo "un 500 es error, no ausencia (código 1)" 1 $?
printf 'bearer' >"$CASO/stub/registro.modo"
afirmar_igual "reto Bearer: pide token con Basic y reintenta" "$D1" "$(REG_USUARIO=cuenta REG_TOKEN=token-secreto consultar cuenta/ticketera-pagos 2>&1)"
afirmar_contiene "el token se pidió al realm con service y scope" 'url = "https://registro.prueba/token?service=registro.prueba&scope=repository:cuenta/ticketera-pagos:pull"' "$(cat "$CASO/stub/configuraciones.log")"
afirmar_no_contiene "las credenciales nunca van en argumentos" "token-secreto" "$(cat "$CASO/stub/llamadas.log")"
printf 'basic' >"$CASO/stub/registro.modo"
afirmar_igual "reto Basic: reintenta con usuario" "$D1" "$(REG_USUARIO=cuenta REG_TOKEN=token-secreto consultar cuenta/ticketera-pagos 2>&1)"
consultar cuenta/ticketera-pagos >/dev/null 2>&1
afirmar_codigo "sin credenciales y con reto Basic no hay respuesta válida" 1 $?

printf '9. rollback manual\n'
nuevo_caso manual
printf '[{"revision":1,"status":"superseded","description":"commit 1"},{"revision":2,"status":"failed","description":"x"},{"revision":3,"status":"deployed","description":"commit 3"}]' >"$CASO/stub/antes.json"
correr sh "$SCRIPTS/rollback.sh" manual pagos staging
afirmar_codigo "manual sin revisión elige la última sana anterior" 0 $?
afirmar_contiene "vuelve a la 1 y no a la 2 que había fallado" "helm rollback pagos 1 -n staging --wait" "$(llamadas)"
nuevo_caso manual2
printf '%s' "$HISTORIAL_DESPUES" >"$CASO/stub/antes.json"
correr sh "$SCRIPTS/rollback.sh" manual pagos produccion 1
afirmar_contiene "manual con revisión explícita" "helm rollback pagos 1 -n produccion --wait" "$(llamadas)"

printf '10. evidencia.json\n'
nuevo_caso evidencia
printf 'pagos|cambió su código (practica5/servicios/pagos/main.go)\n' >"$CASO/salida/afectados.txt"
printf '%s' "$HISTORIAL_ANTES" >"$CASO/stub/antes.json"
printf '%s' "$HISTORIAL_DESPUES" >"$CASO/stub/despues.json"
flujo
correr sh "$SCRIPTS/evidencia.sh" global RAMA develop
correr sh "$SCRIPTS/evidencia.sh" global COMMIT 0123456789abcdef0123456789abcdef01234567
correr sh "$SCRIPTS/evidencia.sh" generar SUCCESS
JSON=$(cat "$CASO/salida/evidencia.json")
afirmar_contiene "rama" '"rama": "develop"' "$JSON"
afirmar_contiene "servicio y razón" '"razon": "cambió su código (practica5/servicios/pagos/main.go)"' "$JSON"
afirmar_contiene "revisiones" '"revision_previa": "1"' "$JSON"
afirmar_contiene "revisión nueva" '"revision_nueva": "2"' "$JSON"
afirmar_contiene "smoke" '"smoke": {"resultado": "ok"' "$JSON"
afirmar_contiene "digests" '"helm": "sha256:1111' "$JSON"
if command -v python3 >/dev/null 2>&1; then
    afirmar_igual "el JSON es válido" "ok" "$(python3 -I -c "import json,sys;json.load(open(sys.argv[1]));print('ok')" "$CASO/salida/evidencia.json" 2>&1)"
fi

terminar prueba-entrega
