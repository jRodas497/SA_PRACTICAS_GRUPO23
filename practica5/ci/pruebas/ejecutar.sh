#!/bin/sh
set -u

# main corre cada prueba-*.sh de esta carpeta y resume cuántas pasaron
main() {
    pr_dir=$(cd "$(dirname "$0")" && pwd)
    pr_malas=0
    pr_total=0
    for pr_archivo in "$pr_dir"/prueba-*.sh; do
        [ -e "$pr_archivo" ] || continue
        case $(basename "$pr_archivo") in
            prueba-*"${1:-}"*) ;;
            *) continue ;;
        esac
        pr_total=$((pr_total + 1))
        printf '== %s\n' "$(basename "$pr_archivo")"
        if ! sh "$pr_archivo"; then
            pr_malas=$((pr_malas + 1))
        fi
    done
    printf '\nArchivos de prueba: %s, con fallas: %s\n' "$pr_total" "$pr_malas"
    [ "$pr_malas" -eq 0 ]
}

main "$@"
