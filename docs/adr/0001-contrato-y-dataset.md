# ADR 0001: contrato y dataset comunes

Estado: propuesto (Isaac Mahanaim Loarca Bautista), pendiente de aprobacion del equipo.

Decision: un unico `proto/evento.proto` (paquete `ticketera.v1`), dataset JSON determinista de 1000 eventos generado con semilla fija y verificado por SHA-256. Detalle en `docs/contrato.md`.
Consecuencias: los cuatro servicios generan stubs desde el mismo archivo. Cambiar el contrato requiere acuerdo de Jorge Manuel Atz Muñoz, Isaac Mahanaim Loarca Bautista y Juan José Rodas Mansilla. Campos y limites son una propuesta, no una exigencia del tutor.
