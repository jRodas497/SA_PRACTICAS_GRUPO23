#!/bin/sh
set -u
PR_DIR=$(cd "$(dirname "$0")" && pwd)
. "$PR_DIR/lib-pruebas.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
SCRIPTS=$PR_DIR/../scripts
RAIZ=$TMP/raiz
mkdir -p "$RAIZ/ejemplo" "$RAIZ/mvn"
cp -r "$PR_DIR/fixtures/go-ejemplo/." "$RAIZ/ejemplo/"
cp -r "$PR_DIR/fixtures/surefire" "$RAIZ/surefire"

cat >"$TMP/mapa.txt" <<MAPA
ejemplogo|go|ejemplo|ejemplo|go|cd $RAIZ/ejemplo && go build ./...|cd $RAIZ/ejemplo && go test -count=1 -v -run 'Test[PO]' ./...|cd $RAIZ/ejemplo && go test -count=1 -v -run 'TestFalla' ./...|x|x|x|x|x|ejemplogo|9090|x
ejemplomvn|java|mvn|mvn|maven|exit 1|mkdir -p $RAIZ/mvn/target/surefire-reports && cp $RAIZ/surefire/TEST-ok.xml $RAIZ/mvn/target/surefire-reports/|mkdir -p $RAIZ/mvn/target/surefire-reports && cp $RAIZ/surefire/TEST-omitidas.xml $RAIZ/mvn/target/surefire-reports/|$RAIZ/mvn/target/surefire-reports/TEST-*.xml|x|x|x|x|ejemplomvn|9090|x
fallamvn|java|mvn|mvn|maven|true|mkdir -p $RAIZ/mvn/target/surefire-reports && cp $RAIZ/surefire/TEST-falla.xml $RAIZ/mvn/target/surefire-reports/ && exit 1|true|$RAIZ/mvn/target/surefire-reports/TEST-*.xml|x|x|x|x|fallamvn|9090|x
sinreporte|java|mvn|mvn|maven|true|true|true|$RAIZ/mvn/target/surefire-reports/TEST-*.xml|x|x|x|x|sinreporte|9090|x
MAPA

# correr ejecuta ejecutar-pruebas.sh con las variables de aislamiento y devuelve su código
correr() {
    P5_RAIZ=$RAIZ P5_MAPA=$TMP/mapa.txt P5_SALIDA=$TMP/salida P5_CACHE=$TMP/cache sh "$SCRIPTS/ejecutar-pruebas.sh" "$@" >"$TMP/log.txt" 2>&1
}

# estado imprime una clave del estado de un servicio
estado() {
    sed -n "s/^$2=//p" "$TMP/salida/estado/$1.env"
}

printf '1. conversor de go test -v\n'
SALIDA_GO=$(printf '%s\n' '=== RUN   TestA' '--- PASS: TestA (0.01s)' '=== RUN   TestB' '    b_test.go:9: algo <raro> & "malo"' '--- FAIL: TestB (0.02s)' '=== RUN   TestC' '--- SKIP: TestC (0.00s)' '    c_test.go:5: omitida' 'FAIL' 'FAIL	ejemplo/uno	0.05s' '=== RUN   TestD' '--- PASS: TestD (0.00s)' 'PASS' 'ok  	ejemplo/dos	0.01s' '?   	ejemplo/tres	[no test files]' 'panic: boom' 'FAIL	ejemplo/cuatro	0.30s' | sh "$SCRIPTS/go-a-junit.sh")
afirmar_contiene "suite uno con 3 pruebas, 1 falla y 1 omitida" 'name="ejemplo/uno" tests="3" failures="1" errors="0" skipped="1"' "$SALIDA_GO"
afirmar_contiene "suite dos con 1 prueba" 'name="ejemplo/dos" tests="1" failures="0"' "$SALIDA_GO"
afirmar_contiene "el paquete sin pruebas fallido queda como falla" 'name="ejemplo/cuatro" tests="1" failures="1"' "$SALIDA_GO"
afirmar_contiene "el texto de la falla va dentro de CDATA sin alterarse" '<![CDATA[    b_test.go:9: algo <raro> & "malo"' "$SALIDA_GO"
afirmar_no_contiene "el paquete sin archivos de prueba no aparece" 'ejemplo/tres' "$SALIDA_GO"

printf '2. pruebas de Go reales\n'
if command -v go >/dev/null 2>&1; then
    correr compilar ejemplogo
    afirmar_codigo "compilar Go termina bien" 0 $?
    correr unitarias ejemplogo
    afirmar_codigo "unitarias de Go pasan" 0 $?
    afirmar_igual "se registran 3 pruebas (incluye el subtest) y 1 omitida" "3 1" "$(estado ejemplogo UNITARIAS_TESTS) $(estado ejemplogo UNITARIAS_OMITIDAS)"
    afirmar_igual "el reporte JUnit existe" "si" "$([ -f "$TMP/salida/junit/ejemplogo-unitarias/ejemplogo.xml" ] && echo si || echo no)"
    correr integracion ejemplogo
    afirmar_codigo "una prueba de Go que falla detiene la fase" 1 $?
    afirmar_igual "el resultado queda como falla" "falla" "$(estado ejemplogo INTEGRACION_RESULTADO)"
    afirmar_contiene "el mensaje dice cuántas fallaron" "1 pruebas con falla" "$(cat "$TMP/log.txt")"
else
    printf '  OMITE  no hay go en el equipo\n'
fi

printf '3. reportes de Maven\n'
correr unitarias ejemplomvn
afirmar_codigo "unitarias de Maven pasan" 0 $?
afirmar_igual "3 pruebas y 1 omitida, aunque el XML tenga los atributos en varias líneas" "3 1" "$(estado ejemplomvn UNITARIAS_TESTS) $(estado ejemplomvn UNITARIAS_OMITIDAS)"
afirmar_igual "el reporte se copia a la carpeta de Jenkins" "si" "$([ -f "$TMP/salida/junit/ejemplomvn-unitarias/TEST-ok.xml" ] && echo si || echo no)"
correr integracion ejemplomvn
afirmar_codigo "integración con todo omitido avisa pero no falla" 0 $?
afirmar_contiene "el aviso queda en el log" "omitió todas sus pruebas" "$(cat "$TMP/log.txt")"
afirmar_igual "el estado dice sin_ejecutar" "sin_ejecutar" "$(estado ejemplomvn INTEGRACION_RESULTADO)"
INTEGRACION_EXIGIR_EJECUCION=1 correr integracion ejemplomvn
afirmar_codigo "con la exigencia activada falla" 1 $?
correr compilar ejemplomvn
afirmar_codigo "compilación fallida detiene" 1 $?
correr unitarias fallamvn
afirmar_codigo "una falla de JUnit detiene" 1 $?
afirmar_igual "se cuentan la falla" "2 1" "$(estado fallamvn UNITARIAS_TESTS) $(estado fallamvn UNITARIAS_FALLAS)"
correr unitarias sinreporte
afirmar_codigo "sin reportes falla" 1 $?
afirmar_contiene "el motivo dice que no hay reporte" "ningún reporte JUnit" "$(cat "$TMP/log.txt")"
correr unitarias noexiste
afirmar_codigo "servicio fuera del mapa falla" 1 $?

terminar prueba-ejecutar-pruebas
