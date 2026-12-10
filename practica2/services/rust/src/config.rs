//! config lee la configuración del servicio desde variables de entorno

/// PUERTO_POR_DEFECTO es el puerto gRPC que se usa si GRPC_PORT no tiene valor
pub const PUERTO_POR_DEFECTO: u16 = 50051;

/// RUTA_DATOS_POR_DEFECTO es la ubicación del JSON si EVENTOS_PATH no tiene valor
pub const RUTA_DATOS_POR_DEFECTO: &str = "/data/eventos.json";

/// Config reúne los valores que necesita el servicio para arrancar
#[derive(Debug, PartialEq, Eq)]
pub struct Config {
    pub puerto: u16,
    pub ruta_datos: String,
}

/// cargar recibe la función que lee las variables y devuelve la configuración validada
pub fn cargar(leer: impl Fn(&str) -> Option<String>) -> Result<Config, String> {
    let valor_de = |nombre: &str| {
        leer(nombre)
            .map(|valor| valor.trim().to_owned())
            .filter(|valor| !valor.is_empty())
    };

    let puerto = match valor_de("GRPC_PORT") {
        None => PUERTO_POR_DEFECTO,
        Some(valor) => valor
            .parse::<u16>()
            .ok()
            .filter(|puerto| *puerto != 0)
            .ok_or_else(|| {
                format!("GRPC_PORT debe ser un número entre 1 y 65535, se recibió {valor:?}")
            })?,
    };

    let ruta_datos = valor_de("EVENTOS_PATH").unwrap_or_else(|| RUTA_DATOS_POR_DEFECTO.to_owned());

    Ok(Config { puerto, ruta_datos })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// lector arma una función de lectura a partir de pares de nombre y valor
    fn lector<'a>(valores: &'a [(&str, &str)]) -> impl Fn(&str) -> Option<String> + 'a {
        move |nombre| {
            valores
                .iter()
                .find(|(clave, _)| *clave == nombre)
                .map(|(_, valor)| (*valor).to_owned())
        }
    }

    /// sin_variables_usa_los_valores_por_defecto revisa la configuración sin entorno
    #[test]
    fn sin_variables_usa_los_valores_por_defecto() {
        let config = cargar(lector(&[])).unwrap();

        assert_eq!(config.puerto, PUERTO_POR_DEFECTO);
        assert_eq!(config.ruta_datos, RUTA_DATOS_POR_DEFECTO);
    }

    /// con_variables_usa_los_valores_propios revisa que se respete lo definido
    #[test]
    fn con_variables_usa_los_valores_propios() {
        let valores = [("GRPC_PORT", "6000"), ("EVENTOS_PATH", "/tmp/eventos.json")];

        let config = cargar(lector(&valores)).unwrap();

        assert_eq!(config.puerto, 6000);
        assert_eq!(config.ruta_datos, "/tmp/eventos.json");
    }

    /// recorta_espacios_y_trata_lo_vacio_como_ausente revisa la limpieza de valores
    #[test]
    fn recorta_espacios_y_trata_lo_vacio_como_ausente() {
        let valores = [("GRPC_PORT", " 6000 "), ("EVENTOS_PATH", "   ")];

        let config = cargar(lector(&valores)).unwrap();

        assert_eq!(config.puerto, 6000);
        assert_eq!(config.ruta_datos, RUTA_DATOS_POR_DEFECTO);
    }

    /// rechaza_puertos_invalidos revisa el error con puertos no numéricos o fuera de rango
    #[test]
    fn rechaza_puertos_invalidos() {
        for valor in ["abc", "0", "65536"] {
            let error = cargar(lector(&[("GRPC_PORT", valor)])).unwrap_err();

            assert_eq!(
                error,
                format!("GRPC_PORT debe ser un número entre 1 y 65535, se recibió \"{valor}\"")
            );
        }
    }
}
