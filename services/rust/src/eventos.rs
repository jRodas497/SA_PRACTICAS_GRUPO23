//! eventos mantiene en memoria el catálogo de eventos y permite consultarlo

use std::collections::HashMap;
use std::fs;
use std::path::Path;

use serde::Deserialize;

/// MAXIMO_LISTADO es la cantidad máxima de eventos que devuelve primeros
pub const MAXIMO_LISTADO: usize = 50;

/// Evento representa un evento tal como aparece en el archivo JSON
#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Evento {
    pub id: String,
    pub nombre: String,
    pub descripcion: String,
    pub fecha: String,
    pub ubicacion: String,
}

/// Repositorio guarda los eventos en su orden original junto con un índice por ID
#[derive(Debug)]
pub struct Repositorio {
    eventos: Vec<Evento>,
    indice: HashMap<String, usize>,
}

impl Repositorio {
    /// cargar lee el archivo JSON de la ruta recibida y construye el repositorio
    pub fn cargar(ruta: impl AsRef<Path>) -> Result<Self, String> {
        let ruta = ruta.as_ref();
        let contenido = fs::read(ruta)
            .map_err(|error| format!("no se pudo leer el archivo de eventos {ruta:?}: {error}"))?;
        let eventos: Vec<Evento> = serde_json::from_slice(&contenido).map_err(|error| {
            format!("no se pudo interpretar el archivo de eventos {ruta:?}: {error}")
        })?;
        let indice = eventos
            .iter()
            .enumerate()
            .map(|(posicion, evento)| (evento.id.clone(), posicion))
            .collect();

        Ok(Self { eventos, indice })
    }

    /// obtener busca un evento por su ID exacto
    pub fn obtener(&self, id: &str) -> Option<&Evento> {
        self.indice.get(id).map(|&posicion| &self.eventos[posicion])
    }

    /// primeros devuelve los primeros eventos hasta el máximo del listado
    pub fn primeros(&self) -> &[Evento] {
        &self.eventos[..self.eventos.len().min(MAXIMO_LISTADO)]
    }

    /// total devuelve la cantidad de eventos cargados
    pub fn total(&self) -> usize {
        self.eventos.len()
    }
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use super::*;

    /// RUTA_DATASET es la ubicación del JSON compartido
    const RUTA_DATASET: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../data/eventos.json");

    /// ruta_temporal arma una ruta propia de este proceso en el directorio temporal
    fn ruta_temporal(nombre: &str) -> PathBuf {
        std::env::temp_dir().join(format!("eventos-{}-{nombre}", std::process::id()))
    }

    /// cargar_contenido construye el repositorio desde un archivo temporal que luego borra
    fn cargar_contenido(nombre: &str, contenido: &str) -> Result<Repositorio, String> {
        let ruta = ruta_temporal(nombre);
        fs::write(&ruta, contenido).unwrap();
        let resultado = Repositorio::cargar(&ruta);
        fs::remove_file(&ruta).unwrap();
        resultado
    }

    /// cargar_dataset construye el repositorio con el JSON compartido
    fn cargar_dataset() -> Repositorio {
        Repositorio::cargar(RUTA_DATASET).unwrap()
    }

    /// falla_si_el_archivo_no_existe revisa el error de lectura
    #[test]
    fn falla_si_el_archivo_no_existe() {
        let error = Repositorio::cargar(ruta_temporal("no-existe.json")).unwrap_err();

        assert!(error.starts_with("no se pudo leer"), "{error}");
    }

    /// falla_si_el_json_esta_roto revisa el error de interpretación
    #[test]
    fn falla_si_el_json_esta_roto() {
        let error = cargar_contenido("roto.json", r#"[{"id": "EVT-0001""#).unwrap_err();

        assert!(error.starts_with("no se pudo interpretar"), "{error}");
    }

    /// carga_todos_los_eventos revisa la cantidad de eventos del JSON compartido
    #[test]
    fn carga_todos_los_eventos() {
        assert_eq!(cargar_dataset().total(), 1000);
    }

    /// primeros_devuelve_cincuenta_en_orden revisa el listado del JSON compartido
    #[test]
    fn primeros_devuelve_cincuenta_en_orden() {
        let repositorio = cargar_dataset();

        let ids: Vec<&str> = repositorio
            .primeros()
            .iter()
            .map(|evento| evento.id.as_str())
            .collect();

        let esperados: Vec<String> = (1..=50).map(|numero| format!("EVT-{numero:04}")).collect();
        assert_eq!(ids, esperados);
    }

    /// primeros_con_pocos_eventos_respeta_el_archivo revisa que no se reordene ni se exceda
    #[test]
    fn primeros_con_pocos_eventos_respeta_el_archivo() {
        let repositorio = cargar_contenido("pocos.json", r#"[{"id": "B"}, {"id": "A"}]"#).unwrap();

        let ids: Vec<&str> = repositorio
            .primeros()
            .iter()
            .map(|evento| evento.id.as_str())
            .collect();

        assert_eq!(ids, ["B", "A"]);
    }

    /// obtener_busca_el_id_exacto revisa mayúsculas, espacios y el último evento
    #[test]
    fn obtener_busca_el_id_exacto() {
        let repositorio = cargar_dataset();

        assert_eq!(repositorio.obtener("EVT-1000").unwrap().id, "EVT-1000");
        for id in ["evt-0001", " EVT-0001 ", ""] {
            assert!(repositorio.obtener(id).is_none(), "{id:?}");
        }
    }
}
