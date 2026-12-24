"""Genera los tres dashboards JSON de la práctica 6 (servicios, kubernetes, negocio) en la carpeta indicada.

Los JSON de dashboards/ salen de aquí; un cambio se hace en este archivo y se vuelven a generar:
    python3 observabilidad/grafana/generar-dashboards.py observabilidad/grafana/dashboards
"""
import json
import sys
from pathlib import Path

PROM = {"type": "prometheus", "uid": "prometheus"}
LOKI = {"type": "loki", "uid": "loki"}
# Según el contrato de integración, todo código distinto de OK es un error
ERRORES = 'code!="OK"'
# Las series cuyo nombre empieza con "límite" se dibujan punteadas y sin relleno
LIMITE = {"matcher": {"id": "byRegexp", "options": "^límite.*"}, "properties": [
    {"id": "custom.lineStyle", "value": {"fill": "dash", "dash": [10, 10]}},
    {"id": "custom.fillOpacity", "value": 0}]}


class Tablero:
    def __init__(self, uid, titulo, descripcion):
        self.uid, self.titulo, self.descripcion = uid, titulo, descripcion
        self.paneles, self.variables, self.y, self.siguiente_id = [], [], 0, 1

    def fila(self, titulo):
        self.paneles.append({"id": self._id(), "type": "row", "title": titulo, "collapsed": False,
                             "gridPos": {"h": 1, "w": 24, "x": 0, "y": self.y}, "panels": []})
        self.y += 1

    def lado_a_lado(self, *paneles, alto=8):
        ancho, x = 24 // len(paneles), 0
        for panel in paneles:
            panel["id"] = self._id()
            panel["gridPos"] = {"h": alto, "w": ancho, "x": x, "y": self.y}
            self.paneles.append(panel)
            x += ancho
        self.y += alto

    def _id(self):
        self.siguiente_id += 1
        return self.siguiente_id - 1

    def json(self):
        return {
            "uid": self.uid,
            "title": self.titulo,
            "description": self.descripcion,
            "tags": ["ticketera", "practica6"],
            "timezone": "browser",
            "editable": True,
            "graphTooltip": 1,
            "refresh": "30s",
            "time": {"from": "now-30m", "to": "now"},
            "schemaVersion": 41,
            "version": 1,
            "links": [{"title": "Tableros de la Ticketera", "type": "dashboards", "tags": ["ticketera"],
                       "asDropdown": True, "includeVars": True, "keepTime": True}],
            "templating": {"list": self.variables},
            "annotations": {"list": []},
            "panels": self.paneles,
        }


def consulta(expr, leyenda, ref="A", ds=PROM, **extra):
    return {"refId": ref, "datasource": ds, "expr": expr, "legendFormat": leyenda, **extra}


def serie(titulo, descripcion, consultas, unidad, ds=PROM, umbral=None, apilado=False, barras=False, minimo=0,
          limites=False):
    defaults = {"unit": unidad, "min": minimo, "custom": {
        "drawStyle": "bars" if barras else "line", "lineWidth": 2, "fillOpacity": 60 if barras else 10,
        "showPoints": "never", "spanNulls": False,
        "stacking": {"mode": "normal" if apilado else "none", "group": "A"}}}
    if umbral is not None:
        defaults["thresholds"] = {"mode": "absolute", "steps": [
            {"color": "green", "value": None}, {"color": "red", "value": umbral}]}
        defaults["custom"]["thresholdsStyle"] = {"mode": "line+area"}
    return {"type": "timeseries", "title": titulo, "description": descripcion, "datasource": ds,
            "targets": consulta_lista(consultas),
            "fieldConfig": {"defaults": defaults, "overrides": [LIMITE] if limites else []},
            "options": {"legend": {"displayMode": "table", "placement": "right", "calcs": ["lastNotNull", "max"]},
                        "tooltip": {"mode": "multi", "sort": "desc"}}}


def numero(titulo, descripcion, consultas, unidad, decimales=None, umbral=None, color="blue", color_umbral="red"):
    pasos = [{"color": color, "value": None}]
    if umbral is not None:
        pasos.append({"color": color_umbral, "value": umbral})
    defaults = {"unit": unidad, "thresholds": {"mode": "absolute", "steps": pasos}}
    if decimales is not None:
        defaults["decimals"] = decimales
    return {"type": "stat", "title": titulo, "description": descripcion, "datasource": PROM,
            "targets": consulta_lista(consultas), "fieldConfig": {"defaults": defaults, "overrides": []},
            "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                        "colorMode": "background", "graphMode": "area", "textMode": "value_and_name",
                        "orientation": "horizontal"}}


def logs(titulo, descripcion, expr):
    return {"type": "logs", "title": titulo, "description": descripcion, "datasource": LOKI,
            "targets": [{"refId": "A", "datasource": LOKI, "expr": expr, "queryType": "range"}],
            "options": {"showTime": True, "wrapLogMessage": True, "prettifyLogMessage": False,
                        "enableLogDetails": True, "sortOrder": "Descending", "dedupStrategy": "none"}}


def consulta_lista(consultas):
    return [dict(c, refId=chr(ord("A") + i)) for i, c in enumerate(consultas)]


def variable_consulta(nombre, etiqueta, consulta_valores, descripcion):
    return {"name": nombre, "label": etiqueta, "description": descripcion, "type": "query", "datasource": PROM,
            "query": {"qryType": 1, "query": consulta_valores, "refId": "variable"}, "definition": consulta_valores,
            "refresh": 2, "sort": 1, "multi": True, "includeAll": True, "allValue": ".*",
            "current": {"selected": True, "text": ["All"], "value": ["$__all"]}, "options": []}


def variable_fija(nombre, etiqueta, valores, descripcion, todos=True, multi=True):
    opciones = [{"selected": False, "text": v, "value": v} for v in valores]
    actual = {"selected": True, "text": ["All"], "value": ["$__all"]} if todos else \
        {"selected": True, "text": valores[0], "value": valores[0]}
    return {"name": nombre, "label": etiqueta, "description": descripcion, "type": "custom",
            "query": ",".join(valores), "multi": multi, "includeAll": todos, "allValue": ".*" if todos else None,
            "current": actual, "options": opciones}


def servicios():
    t = Tablero("ticketera-servicios", "Ticketera · Servicios (RED)",
                "Tasa, errores y duración de Órdenes, Inventario y Pagos, con sus logs. Las alertas enlazan aquí con "
                "?var-service=<servicio>.")
    t.variables = [
        variable_consulta("service", "Servicio", "label_values(ticketera_requests_total, service)",
                          "Etiqueta service que cada servicio pone en sus métricas"),
        variable_consulta("method", "Método", 'label_values(ticketera_requests_total{service=~"$service"}, method)',
                          "Método gRPC u operación de Kafka"),
    ]
    sel = 'service=~"$service", method=~"$method"'
    total = f"sum by (service) (rate(ticketera_requests_total{{{sel}}}[$__rate_interval]))"
    errores = f"sum by (service) (rate(ticketera_requests_total{{{sel}, {ERRORES}}}[$__rate_interval]))"
    t.fila("Rate y errores")
    t.lado_a_lado(
        serie("Peticiones por segundo", "Peticiones atendidas por servicio y método",
              [consulta(f"sum by (service, method) (rate(ticketera_requests_total{{{sel}}}[$__rate_interval]))",
                        "{{service}} {{method}}")], "reqps"),
        serie("Errores (%)", "Porcentaje de peticiones que no terminan en OK, como dice el contrato: un asiento "
                             "ocupado también cuenta. La alerta salta sobre 5 % durante 5 minutos. El panel "
                             "Respuestas por código separa cada código",
              [consulta(f"100 * ({errores} or {total} * 0) / clamp_min({total}, 1e-9)", "{{service}}")],
              "percent", umbral=5))
    t.fila("Duración")
    t.lado_a_lado(
        serie("Latencia p50, p95 y p99 por método",
              "Percentiles estimados con histogram_quantile sobre los buckets de ticketera_request_duration_seconds",
              [consulta(f"histogram_quantile({q}, sum by (service, method, le) "
                        f"(rate(ticketera_request_duration_seconds_bucket{{{sel}}}[$__rate_interval])))",
                        f"p{int(q * 100)} {{{{service}}}} {{{{method}}}}") for q in (0.5, 0.95, 0.99)], "s"),
        alto=9)
    t.lado_a_lado(
        serie("Respuestas por código", "Peticiones por segundo según el código gRPC devuelto",
              [consulta(f"sum by (service, code) (rate(ticketera_requests_total{{{sel}}}[$__rate_interval]))",
                        "{{service}} {{code}}")], "reqps", apilado=True, barras=True),
        serie("Logs por nivel", "Líneas de log por minuto, por servicio y nivel (Loki)",
              [consulta('sum by (app, level) (count_over_time({namespace="ticketera", app=~"$service"} [1m]))',
                        "{{app}} {{level}}", ds=LOKI)], "short", ds=LOKI, apilado=True, barras=True))
    t.fila("Logs")
    t.lado_a_lado(
        logs("Advertencias y errores", "Abre una línea y usa el enlace de trace_id para ver su traza en Jaeger",
             '{namespace="ticketera", app=~"$service", level=~"WARN|ERROR"}'), alto=10)
    t.fila("Trazas")
    t.lado_a_lado(
        numero("Collector", "1 si Prometheus lee al Collector de OpenTelemetry; 0 si está caído o sin target",
               [consulta('up{job="otel-collector"} or absent(up{job="otel-collector"}) - 1', "Collector")],
               "short", umbral=1, color="red", color_umbral="green"),
        serie("Exportaciones de trazas con error", "Lotes de spans que un servicio no logró mandar al Collector",
              [consulta('sum by (service) (rate(ticketera_trace_exports_total{result="error"}[$__rate_interval]))',
                        "{{service}}")], "short"), alto=5)
    return t


def kubernetes():
    t = Tablero("ticketera-kubernetes", "Ticketera · Kubernetes",
                "CPU, memoria, reinicios y estado de los pods de la práctica")
    t.variables = [
        variable_fija("namespace", "Namespace", ["ticketera", "kafka", "observability"],
                      "Namespace de los pods", todos=False, multi=False),
        variable_fija("service", "Servicio", ["ordenes", "inventario", "pagos"],
                      "Prefijo del nombre de los pods; Todos incluye también los demás pods del namespace"),
    ]
    sel = 'namespace="$namespace", pod=~"$service.*"'
    contenedores = f'{sel}, container!="", container!="POD"'
    t.fila("Recursos")
    t.lado_a_lado(
        serie("CPU por pod", "Núcleos usados; la línea punteada es el límite del pod",
              [consulta(f"sum by (pod) (rate(container_cpu_usage_seconds_total{{{contenedores}}}[$__rate_interval]))",
                        "{{pod}}"),
               consulta(f'sum by (pod) (kube_pod_container_resource_limits{{{sel}, resource="cpu"}})',
                        "límite {{pod}}")], "cores", limites=True),
        serie("Memoria por pod", "Working set (lo que cuenta el OOM killer); la línea punteada es el límite",
              [consulta(f"sum by (pod) (container_memory_working_set_bytes{{{contenedores}}})", "{{pod}}"),
               consulta(f'sum by (pod) (kube_pod_container_resource_limits{{{sel}, resource="memory"}})',
                        "límite {{pod}}")], "bytes", limites=True))
    t.fila("Estado")
    t.lado_a_lado(
        serie("Reinicios en la última hora", "Reinicios de contenedores por pod (kube-state-metrics)",
              [consulta(f"sum by (pod) (increase(kube_pod_container_status_restarts_total{{{sel}}}[1h]))", "{{pod}}")],
              "short", umbral=1, barras=True),
        numero("Pods listos", "Pods con la condición Ready",
               [consulta(f'sum(kube_pod_status_ready{{{sel}, condition="true"}})', "listos"),
                consulta(f"count(kube_pod_info{{{sel}}})", "total")], "short", color="green"),
        numero("Último OOMKilled", "Contenedores cuya última terminación fue por falta de memoria",
               [consulta(f'sum(kube_pod_container_status_last_terminated_reason{{{sel}, reason="OOMKilled"}}) or vector(0)',
                         "OOMKilled")], "short", umbral=1, color="green"))
    return t


def negocio():
    t = Tablero("ticketera-negocio", "Ticketera · Negocio",
                "Órdenes, reservas, pagos rechazados y lag del consumidor de Pagos")
    por_minuto = "60 * sum(rate({}[$__rate_interval]))"
    t.fila("Por minuto")
    t.lado_a_lado(
        numero("Órdenes por minuto", "Órdenes creadas por Órdenes",
               [consulta(por_minuto.format("ticketera_orders_created_total"), "órdenes/min")], "short", decimales=1),
        numero("Pagos rechazados por minuto", "Pagos rechazados por Pagos",
               [consulta(por_minuto.format("ticketera_payments_rejected_total"), "rechazos/min")], "short",
               decimales=1, color="orange"),
        numero("Lag de Pagos", "Mensajes de ordenes.creadas que el consumer group pagos todavía no procesa",
               [consulta('sum(kafka_consumergroup_lag{consumergroup="pagos", topic="ordenes.creadas"})', "lag")],
               "short", umbral=100, color="green"), alto=5)
    t.lado_a_lado(
        serie("Órdenes y pagos", "Órdenes creadas, pagos aprobados y pagos rechazados por minuto",
              [consulta(por_minuto.format("ticketera_orders_created_total"), "órdenes creadas"),
               consulta(por_minuto.format("ticketera_payments_approved_total"), "pagos aprobados"),
               consulta(por_minuto.format("ticketera_payments_rejected_total"), "pagos rechazados")],
              "short"),
        serie("Reservas por resultado", "Reservas de Inventario por minuto: created, unavailable, rejected y error",
              [consulta("60 * sum by (result) (rate(ticketera_reservations_total[$__rate_interval]))", "{{result}}")],
              "short", apilado=True, barras=True))
    t.fila("Kafka e inventario")
    t.lado_a_lado(
        serie("Lag por partición", "kafka_consumergroup_lag del grupo pagos en ordenes.creadas",
              [consulta('sum by (partition) (kafka_consumergroup_lag{consumergroup="pagos", topic="ordenes.creadas"})',
                        "partición {{partition}}")], "short"),
        serie("Asientos por evento", "Asientos disponibles, reservados y vendidos que publica Inventario",
              [consulta("sum by (evento_id) (ticketera_asientos_disponibles)", "disponibles {{evento_id}}"),
               consulta("sum by (evento_id) (ticketera_asientos_reservados)", "reservados {{evento_id}}")], "short"))
    return t


def main():
    destino = Path(sys.argv[1])
    destino.mkdir(parents=True, exist_ok=True)
    for nombre, tablero in (("servicios", servicios()), ("kubernetes", kubernetes()), ("negocio", negocio())):
        (destino / f"{nombre}.json").write_text(json.dumps(tablero.json(), ensure_ascii=False, indent=2) + "\n")
        print(nombre, len(tablero.paneles), "paneles")


if __name__ == "__main__":
    main()
