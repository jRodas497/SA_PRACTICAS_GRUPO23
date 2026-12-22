#!/bin/sh
set -eu

# main convierte la salida de go test -v recibida por la entrada estándar en un reporte JUnit XML en la salida estándar
main() {
    awk '
    function esc(t) {
        gsub(/&/, "\\&amp;", t)
        gsub(/</, "\\&lt;", t)
        gsub(/>/, "\\&gt;", t)
        gsub(/"/, "\\&quot;", t)
        return t
    }
    function cdata(t) {
        gsub(/\]\]>/, "]]]]><![CDATA[>", t)
        return "<![CDATA[" t "]]>"
    }
    function cerrar(paquete, duracion, resultado,    i, casos, fallas, omitidas, cuerpo, sintetico) {
        casos = n
        fallas = 0
        omitidas = 0
        cuerpo = ""
        for (i = 1; i <= n; i++) {
            cuerpo = cuerpo "    <testcase classname=\"" esc(paquete) "\" name=\"" esc(nombre[i]) "\" time=\"" tiempo[i] "\">"
            if (estado[i] == "FAIL") {
                fallas++
                cuerpo = cuerpo "<failure message=\"" esc(nombre[i]) " falló\">" cdata(salida[i]) "</failure>"
            } else if (estado[i] == "SKIP") {
                omitidas++
                cuerpo = cuerpo "<skipped/>"
            }
            cuerpo = cuerpo "</testcase>\n"
        }
        if (resultado == "FAIL" && fallas == 0) {
            casos++
            fallas++
            cuerpo = cuerpo "    <testcase classname=\"" esc(paquete) "\" name=\"" esc(paquete) "\" time=\"" duracion "\"><failure message=\"el paquete falló sin una prueba fallida\">" cdata(pendiente) "</failure></testcase>\n"
        }
        suites[++total] = "  <testsuite name=\"" esc(paquete) "\" tests=\"" casos "\" failures=\"" fallas "\" errors=\"0\" skipped=\"" omitidas "\" time=\"" duracion "\">\n" cuerpo "  </testsuite>\n"
        n = 0
        pendiente = ""
    }
    BEGIN { n = 0; total = 0; pendiente = "" }
    /^=== (RUN|PAUSE|CONT|NAME)/ { next }
    /^[[:space:]]*--- (PASS|FAIL|SKIP): / {
        n++
        estado[n] = $2
        sub(/:$/, "", estado[n])
        nombre[n] = $3
        t = $4
        gsub(/[()s]/, "", t)
        tiempo[n] = t
        salida[n] = pendiente
        pendiente = ""
        next
    }
    /^(ok|FAIL)[[:space:]]+[^[:space:]]+/ {
        paquete = $2
        d = "0"
        for (i = 3; i <= NF; i++) {
            if ($i ~ /^[0-9.]+s$/) { d = $i; sub(/s$/, "", d) }
        }
        cerrar(paquete, d, $1)
        next
    }
    /^(PASS|FAIL)$/ { next }
    /^\?[[:space:]]/ { pendiente = ""; next }
    { pendiente = pendiente $0 "\n" }
    END {
        print "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        print "<testsuites>"
        for (i = 1; i <= total; i++) printf "%s", suites[i]
        print "</testsuites>"
    }'
}

main "$@"
