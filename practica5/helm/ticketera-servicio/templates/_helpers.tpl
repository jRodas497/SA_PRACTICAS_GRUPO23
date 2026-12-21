{{/* Nombre del servicio; sin él no hay nada que desplegar */}}
{{- define "ticketera-servicio.nombre" -}}
{{- required "nombre es obligatorio (inventario o pagos)" .Values.nombre -}}
{{- end }}

{{/* Etiquetas de todos los objetos */}}
{{- define "ticketera-servicio.etiquetas" -}}
app.kubernetes.io/name: {{ include "ticketera-servicio.nombre" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.imagen.tag | toString | quote }}
app.kubernetes.io/part-of: ticketera
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}

{{/* Selector estable: no incluye la versión, que cambia en cada despliegue */}}
{{- define "ticketera-servicio.selector" -}}
app.kubernetes.io/name: {{ include "ticketera-servicio.nombre" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* Imagen repositorio:tag, o repositorio:tag@digest si hay digest. Rechaza latest y un tag que no sea texto */}}
{{- define "ticketera-servicio.imagen" -}}
{{- $repositorio := required "imagen.repositorio es obligatorio" .Values.imagen.repositorio -}}
{{- $tag := required "imagen.tag es obligatorio: el pipeline pasa el hash corto del commit" .Values.imagen.tag -}}
{{- if not (kindIs "string" $tag) -}}
{{- fail "imagen.tag debe ser texto: un hash de solo dígitos pasado con --set se vuelve número; usar --set-string" -}}
{{- end -}}
{{- if eq $tag "latest" -}}
{{- fail "imagen.tag no puede ser latest: se usa el hash corto del commit" -}}
{{- end -}}
{{- if .Values.imagen.digest -}}
{{- printf "%s:%s@%s" $repositorio $tag .Values.imagen.digest -}}
{{- else -}}
{{- printf "%s:%s" $repositorio $tag -}}
{{- end -}}
{{- end }}

{{/* Variables de entorno que vienen del Secret referenciado */}}
{{- define "ticketera-servicio.entornoSecreto" -}}
{{- if .Values.secreto.nombre }}
{{- range $variable, $clave := .Values.secreto.variables }}
- name: {{ $variable }}
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.secreto.nombre }}
      key: {{ $clave }}
{{- end }}
{{- end }}
{{- end }}

{{/* Contexto de seguridad de cada contenedor: sin privilegios y con la raíz de solo lectura */}}
{{- define "ticketera-servicio.seguridadContenedor" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end }}
