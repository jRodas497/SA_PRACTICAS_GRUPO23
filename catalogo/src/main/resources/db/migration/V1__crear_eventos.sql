CREATE TABLE eventos (
    id UUID PRIMARY KEY,
    nombre TEXT NOT NULL CHECK (length(btrim(nombre)) > 0),
    descripcion TEXT NOT NULL DEFAULT '',
    fecha TIMESTAMPTZ NOT NULL,
    ubicacion TEXT NOT NULL CHECK (length(btrim(ubicacion)) > 0),
    estado TEXT NOT NULL CHECK (estado IN ('ACTIVO', 'CANCELADO'))
);
