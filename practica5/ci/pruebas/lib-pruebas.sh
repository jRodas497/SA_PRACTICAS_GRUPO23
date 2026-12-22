#!/bin/sh

PR_TOTAL=0
PR_FALLAS=0

# recortar imprime como máximo los primeros 300 caracteres del texto recibido
recortar() {
    printf '%s' "$1" | head -c 300
}

# afirmar_igual compara el valor esperado con el obtenido y cuenta el resultado
afirmar_igual() {
    PR_TOTAL=$((PR_TOTAL + 1))
    if [ "$2" = "$3" ]; then
        printf '  PASA   %s\n' "$1"
    else
        PR_FALLAS=$((PR_FALLAS + 1))
        printf '  FALLA  %s\n         esperado: [%s]\n         obtenido: [%s]\n' "$1" "$2" "$3"
    fi
}

# afirmar_contiene comprueba que el texto obtenido incluya el fragmento esperado
afirmar_contiene() {
    PR_TOTAL=$((PR_TOTAL + 1))
    case $3 in
        *"$2"*) printf '  PASA   %s\n' "$1" ;;
        *)
            PR_FALLAS=$((PR_FALLAS + 1))
            printf '  FALLA  %s\n         faltó: [%s]\n         en: [%s]\n' "$1" "$2" "$(recortar "$3")"
            ;;
    esac
}

# afirmar_no_contiene comprueba que el texto obtenido no incluya el fragmento recibido
afirmar_no_contiene() {
    PR_TOTAL=$((PR_TOTAL + 1))
    case $3 in
        *"$2"*)
            PR_FALLAS=$((PR_FALLAS + 1))
            printf '  FALLA  %s\n         sobró: [%s]\n         en: [%s]\n' "$1" "$2" "$(recortar "$3")"
            ;;
        *) printf '  PASA   %s\n' "$1" ;;
    esac
}

# afirmar_codigo compara el código de salida de un comando con el esperado
afirmar_codigo() {
    afirmar_igual "$1" "$2" "$3"
}

# terminar imprime el resumen del archivo de pruebas y sale con 1 si hubo fallas
terminar() {
    printf '%s: %s comprobaciones, %s fallas\n' "$1" "$PR_TOTAL" "$PR_FALLAS"
    [ "$PR_FALLAS" -eq 0 ]
}
