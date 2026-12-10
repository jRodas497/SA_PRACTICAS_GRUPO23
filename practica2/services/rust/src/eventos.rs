//! eventos mantiene en memoria el catálogo de eventos y permite consultarlo

use std::collections::HashMap;
use std::fs;
use std::ops::Range;
use std::path::Path;

use serde_json::{Map, Value};

/// MAXIMO_LISTADO es la cantidad máxima de eventos que devuelve primeros
pub const MAXIMO_LISTADO: usize = 50;

/// PATRON_FECHA es la forma exacta de la fecha, donde cada d representa un dígito
const PATRON_FECHA: &[u8] = b"dddd-dd-ddTdd:dd:ddZ";

/// Evento representa un evento tal como aparece en el archivo JSON
#[derive(Debug)]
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
    /// cargar lee el archivo JSON de la ruta recibida, lo valida y construye el repositorio
    pub fn cargar(ruta: impl AsRef<Path>) -> Result<Self, String> {
        let ruta = ruta.as_ref();
        let contenido = fs::read(ruta)
            .map_err(|error| format!("no se pudo leer el archivo de eventos {ruta:?}: {error}"))?;
        let objetos: Vec<Map<String, Value>> =
            serde_json::from_slice(&contenido).map_err(|error| {
                format!("no se pudo interpretar el archivo de eventos {ruta:?}: {error}")
            })?;

        Self::construir(objetos)
    }

    /// construir valida los objetos en su orden y arma el repositorio, o devuelve el primer error
    fn construir(objetos: Vec<Map<String, Value>>) -> Result<Self, String> {
        if objetos.len() < MAXIMO_LISTADO {
            return Err(format!(
                "se necesitan al menos {MAXIMO_LISTADO} eventos, hay {}",
                objetos.len()
            ));
        }

        let mut eventos = Vec::with_capacity(objetos.len());
        let mut indice = HashMap::with_capacity(objetos.len());
        for (posicion, objeto) in objetos.into_iter().enumerate() {
            let numero = posicion + 1;
            let evento =
                leer_evento(objeto).map_err(|error| format!("evento {numero}: {error}"))?;
            if indice.insert(evento.id.clone(), posicion).is_some() {
                return Err(format!(
                    "evento {numero}: el id \"{}\" está repetido",
                    evento.id
                ));
            }
            if !fecha_valida(&evento.fecha) {
                return Err(format!(
                    "evento {numero}: la fecha \"{}\" no tiene el formato yyyy-MM-ddTHH:mm:ssZ",
                    evento.fecha
                ));
            }
            eventos.push(evento);
        }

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

/// leer_evento arma un evento si todos sus campos son texto y el id no está vacío
fn leer_evento(mut objeto: Map<String, Value>) -> Result<Evento, String> {
    let mut texto = |campo: &str| match objeto.remove(campo) {
        Some(Value::String(texto)) => Ok(texto),
        _ => Err(format!("el campo \"{campo}\" falta o no es texto")),
    };
    let evento = Evento {
        id: texto("id")?,
        nombre: texto("nombre")?,
        descripcion: texto("descripcion")?,
        fecha: texto("fecha")?,
        ubicacion: texto("ubicacion")?,
    };

    if evento.id.is_empty() {
        return Err("el id está vacío".to_owned());
    }

    Ok(evento)
}

/// fecha_valida indica si el texto es una fecha y hora existente escrita con el formato exacto
fn fecha_valida(texto: &str) -> bool {
    let bytes = texto.as_bytes();
    let tiene_formato = bytes.len() == PATRON_FECHA.len()
        && bytes
            .iter()
            .zip(PATRON_FECHA)
            .all(|(byte, patron)| match patron {
                b'd' => byte.is_ascii_digit(),
                _ => byte == patron,
            });
    if !tiene_formato {
        return false;
    }

    let numero = |rango: Range<usize>| {
        bytes[rango]
            .iter()
            .fold(0_u32, |total, byte| total * 10 + u32::from(byte - b'0'))
    };
    let anio = numero(0..4);
    let bisiesto =
        anio.is_multiple_of(4) && (!anio.is_multiple_of(100) || anio.is_multiple_of(400));
    let dias = match numero(5..7) {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 if bisiesto => 29,
        2 => 28,
        _ => return false,
    };

    (1..=dias).contains(&numero(8..10))
        && numero(11..13) < 24
        && numero(14..16) < 60
        && numero(17..19) < 60
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use serde_json::json;

    use super::*;

    /// RUTA_DATASET es la ubicación del JSON compartido
    const RUTA_DATASET: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../data/eventos.json");

    /// ruta_temporal arma una ruta propia de este proceso en el directorio temporal
    fn ruta_temporal(nombre: &str) -> PathBuf {
        std::env::temp_dir().join(format!("eventos-{}-{nombre}", std::process::id()))
    }

    /// cargar_contenido construye el repositorio desde un archivo temporal que luego borra
    fn cargar_contenido(nombre: &str, contenido: &[u8]) -> Result<Repositorio, String> {
        let ruta = ruta_temporal(nombre);
        fs::write(&ruta, contenido).unwrap();
        let resultado = Repositorio::cargar(&ruta);
        fs::remove_file(&ruta).unwrap();
        resultado
    }

    /// cargar_objetos escribe los objetos como JSON y construye el repositorio
    fn cargar_objetos(nombre: &str, objetos: &[Value]) -> Result<Repositorio, String> {
        cargar_contenido(nombre, &serde_json::to_vec(objetos).unwrap())
    }

    /// eventos_validos arma la cantidad pedida de eventos correctos con IDs distintos
    fn eventos_validos(cantidad: usize) -> Vec<Value> {
        (1..=cantidad)
            .map(|numero| {
                json!({
                    "id": format!("EVT-{numero:04}"),
                    "nombre": "Nombre",
                    "descripcion": "Descripción",
                    "fecha": "2027-03-26T19:00:00Z",
                    "ubicacion": "Ubicación",
                })
            })
            .collect()
    }

    /// Cambio es una modificación sobre el evento de una posición contada desde 1
    enum Cambio {
        Asignar(usize, &'static str, Value),
        Quitar(usize, &'static str),
    }

    /// aplicar modifica los eventos según el cambio recibido
    fn aplicar(objetos: &mut [Value], cambio: Cambio) {
        match cambio {
            Cambio::Asignar(posicion, campo, valor) => objetos[posicion - 1][campo] = valor,
            Cambio::Quitar(posicion, campo) => {
                objetos[posicion - 1].as_object_mut().unwrap().remove(campo);
            }
        }
    }

    /// sin_texto arma el mensaje esperado cuando un campo del segundo evento no es texto
    fn sin_texto(campo: &str) -> Option<String> {
        Some(format!(
            "evento 2: el campo \"{campo}\" falta o no es texto"
        ))
    }

    /// mala_fecha arma el mensaje esperado cuando la fecha del segundo evento no es válida
    fn mala_fecha(fecha: &str) -> Option<String> {
        Some(format!(
            "evento 2: la fecha \"{fecha}\" no tiene el formato yyyy-MM-ddTHH:mm:ssZ"
        ))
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

    /// falla_si_no_se_puede_interpretar revisa lo que no es UTF-8 ni un arreglo de objetos
    #[test]
    fn falla_si_no_se_puede_interpretar() {
        let casos: [(&str, &[u8]); 7] = [
            ("JSON roto", br#"[{"id": "EVT-0001""#),
            ("raíz objeto", br#"{"id": "EVT-0001"}"#),
            ("raíz null", b"null"),
            ("elemento número", b"[{}, 1]"),
            ("elemento arreglo", br#"[["EVT-0001", "a", "b", "c", "d"]]"#),
            ("elemento null", b"[{}, null]"),
            ("UTF-8 inválido", b"[{\"nombre\": \"\xff\"}]"),
        ];

        for (nombre, contenido) in casos {
            let error = cargar_contenido("interpretar.json", contenido).unwrap_err();

            assert!(
                error.starts_with("no se pudo interpretar el archivo de eventos"),
                "{nombre}: {error}"
            );
        }
    }

    /// exige_el_minimo_de_eventos revisa los límites de la cantidad
    #[test]
    fn exige_el_minimo_de_eventos() {
        let casos = [
            (0, Some("se necesitan al menos 50 eventos, hay 0")),
            (49, Some("se necesitan al menos 50 eventos, hay 49")),
            (50, None),
        ];

        for (cantidad, mensaje) in casos {
            let resultado = cargar_objetos("cantidad.json", &eventos_validos(cantidad));

            assert_eq!(resultado.err().as_deref(), mensaje, "{cantidad}");
        }
    }

    /// valida_cada_evento revisa cada regla sobre los campos y el orden en que se informan
    #[test]
    fn valida_cada_evento() {
        use Cambio::{Asignar, Quitar};

        let repetido = || Some("evento 2: el id \"EVT-0001\" está repetido".to_owned());
        let vacio = || Some("evento 2: el id está vacío".to_owned());
        let fecha = |texto: &str| vec![Asignar(2, "fecha", json!(texto))];

        let casos = [
            ("falta id", vec![Quitar(2, "id")], sin_texto("id")),
            (
                "falta nombre",
                vec![Quitar(2, "nombre")],
                sin_texto("nombre"),
            ),
            (
                "falta descripcion",
                vec![Quitar(2, "descripcion")],
                sin_texto("descripcion"),
            ),
            ("falta fecha", vec![Quitar(2, "fecha")], sin_texto("fecha")),
            (
                "falta ubicacion",
                vec![Quitar(2, "ubicacion")],
                sin_texto("ubicacion"),
            ),
            (
                "campo null",
                vec![Asignar(2, "nombre", Value::Null)],
                sin_texto("nombre"),
            ),
            (
                "campo número",
                vec![Asignar(2, "id", json!(7))],
                sin_texto("id"),
            ),
            (
                "clave ID",
                vec![Quitar(2, "id"), Asignar(2, "ID", json!("EVT-0002"))],
                sin_texto("id"),
            ),
            (
                "orden de los campos",
                vec![Quitar(2, "fecha"), Quitar(2, "nombre")],
                sin_texto("nombre"),
            ),
            (
                "campos antes que id vacío",
                vec![Asignar(2, "id", json!("")), Quitar(2, "ubicacion")],
                sin_texto("ubicacion"),
            ),
            ("id vacío", vec![Asignar(2, "id", json!(""))], vacio()),
            ("id con espacios", vec![Asignar(2, "id", json!(" "))], None),
            (
                "id repetido",
                vec![Asignar(2, "id", json!("EVT-0001"))],
                repetido(),
            ),
            (
                "id repetido antes que fecha",
                vec![
                    Asignar(2, "id", json!("EVT-0001")),
                    Asignar(2, "fecha", json!("")),
                ],
                repetido(),
            ),
            (
                "primer evento con error",
                vec![Quitar(3, "id"), Asignar(2, "id", json!(""))],
                vacio(),
            ),
            (
                "textos vacíos",
                vec![
                    Asignar(2, "nombre", json!("")),
                    Asignar(2, "descripcion", json!("")),
                    Asignar(2, "ubicacion", json!("")),
                ],
                None,
            ),
            (
                "campo adicional",
                vec![Asignar(2, "precio", json!(10))],
                None,
            ),
            ("fecha vacía", fecha(""), mala_fecha("")),
            (
                "día inexistente",
                fecha("2027-02-30T19:00:00Z"),
                mala_fecha("2027-02-30T19:00:00Z"),
            ),
            ("año bisiesto", fecha("2028-02-29T19:00:00Z"), None),
            (
                "año no bisiesto",
                fecha("2100-02-29T19:00:00Z"),
                mala_fecha("2100-02-29T19:00:00Z"),
            ),
            (
                "hora de un dígito",
                fecha("2027-03-26T9:00:00Z"),
                mala_fecha("2027-03-26T9:00:00Z"),
            ),
            (
                "decimales",
                fecha("2027-03-26T19:00:00.5Z"),
                mala_fecha("2027-03-26T19:00:00.5Z"),
            ),
            (
                "desfase",
                fecha("2027-03-26T19:00:00+00:00"),
                mala_fecha("2027-03-26T19:00:00+00:00"),
            ),
            (
                "segundo 60",
                fecha("2027-03-26T19:00:60Z"),
                mala_fecha("2027-03-26T19:00:60Z"),
            ),
            (
                "hora 24",
                fecha("2027-03-26T24:00:00Z"),
                mala_fecha("2027-03-26T24:00:00Z"),
            ),
        ];

        for (nombre, cambios, mensaje) in casos {
            let mut objetos = eventos_validos(MAXIMO_LISTADO);
            for cambio in cambios {
                aplicar(&mut objetos, cambio);
            }

            let resultado = cargar_objetos("validacion.json", &objetos);

            assert_eq!(resultado.err(), mensaje, "{nombre}");
        }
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

    /// primeros_respeta_el_orden_del_archivo revisa que no se reordenen los eventos
    #[test]
    fn primeros_respeta_el_orden_del_archivo() {
        let mut objetos = eventos_validos(MAXIMO_LISTADO + 1);
        objetos.reverse();

        let repositorio = cargar_objetos("orden.json", &objetos).unwrap();

        let primeros = repositorio.primeros();
        assert_eq!(primeros.len(), 50);
        assert_eq!(primeros[0].id, "EVT-0051");
        assert_eq!(primeros[49].id, "EVT-0002");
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
