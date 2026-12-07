//! servicio implementa los métodos gRPC de consulta de eventos

use tonic::{Request, Response, Status};

use crate::eventos::{self, Repositorio};
use crate::proto;
use crate::proto::evento_service_server::EventoService;

/// Servicio atiende las consultas usando el repositorio en memoria
#[derive(Debug)]
pub struct Servicio {
    repositorio: Repositorio,
}

impl Servicio {
    /// nuevo crea el servicio a partir de un repositorio ya cargado
    pub fn nuevo(repositorio: Repositorio) -> Self {
        Self { repositorio }
    }
}

#[tonic::async_trait]
impl EventoService for Servicio {
    /// obtener_evento devuelve el evento con el ID solicitado
    async fn obtener_evento(
        &self,
        solicitud: Request<proto::ObtenerEventoRequest>,
    ) -> Result<Response<proto::Evento>, Status> {
        let id = solicitud.into_inner().id;
        if id.is_empty() {
            return Err(Status::invalid_argument("el id es obligatorio"));
        }

        let evento = self
            .repositorio
            .obtener(&id)
            .ok_or_else(|| Status::not_found(format!("no existe un evento con el id {id:?}")))?;

        Ok(Response::new(a_mensaje(evento)))
    }

    /// listar_eventos devuelve los primeros eventos en su orden original
    async fn listar_eventos(
        &self,
        _solicitud: Request<proto::ListarEventosRequest>,
    ) -> Result<Response<proto::ListarEventosResponse>, Status> {
        let eventos = self.repositorio.primeros().iter().map(a_mensaje).collect();

        Ok(Response::new(proto::ListarEventosResponse { eventos }))
    }
}

/// a_mensaje construye un mensaje protobuf nuevo a partir de un evento
fn a_mensaje(evento: &eventos::Evento) -> proto::Evento {
    proto::Evento {
        id: evento.id.clone(),
        nombre: evento.nombre.clone(),
        descripcion: evento.descripcion.clone(),
        fecha: evento.fecha.clone(),
        ubicacion: evento.ubicacion.clone(),
    }
}

#[cfg(test)]
mod tests {
    use tonic::Code;

    use super::*;

    /// RUTA_DATASET es la ubicación del JSON compartido
    const RUTA_DATASET: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../data/eventos.json");

    /// nuevo_servicio crea el servicio con el JSON compartido
    fn nuevo_servicio() -> Servicio {
        Servicio::nuevo(Repositorio::cargar(RUTA_DATASET).unwrap())
    }

    /// pedir llama a obtener_evento con el ID recibido
    async fn pedir(id: &str) -> Result<proto::Evento, Status> {
        let solicitud = Request::new(proto::ObtenerEventoRequest { id: id.to_owned() });
        let respuesta = nuevo_servicio().obtener_evento(solicitud).await?;
        Ok(respuesta.into_inner())
    }

    /// obtener_evento_devuelve_el_evento_pedido revisa el primero y el último
    #[tokio::test]
    async fn obtener_evento_devuelve_el_evento_pedido() {
        for id in ["EVT-0001", "EVT-1000"] {
            assert_eq!(pedir(id).await.unwrap().id, id);
        }
    }

    /// obtener_evento_exige_el_id revisa el error con el ID vacío
    #[tokio::test]
    async fn obtener_evento_exige_el_id() {
        let estado = pedir("").await.unwrap_err();

        assert_eq!(estado.code(), Code::InvalidArgument);
        assert_eq!(estado.message(), "el id es obligatorio");
    }

    /// obtener_evento_informa_los_inexistentes revisa el error con IDs desconocidos
    #[tokio::test]
    async fn obtener_evento_informa_los_inexistentes() {
        for id in ["NO-EXISTE", "evt-0001", "EVT-1001"] {
            let estado = pedir(id).await.unwrap_err();

            assert_eq!(estado.code(), Code::NotFound);
            assert_eq!(
                estado.message(),
                format!("no existe un evento con el id \"{id}\"")
            );
        }
    }

    /// listar_eventos_devuelve_cincuenta_en_orden revisa la cantidad, el orden y los campos
    #[tokio::test]
    async fn listar_eventos_devuelve_cincuenta_en_orden() {
        let solicitud = Request::new(proto::ListarEventosRequest {});

        let respuesta = nuevo_servicio().listar_eventos(solicitud).await.unwrap();

        let lista = respuesta.into_inner().eventos;
        let ids: Vec<&str> = lista.iter().map(|evento| evento.id.as_str()).collect();
        let esperados: Vec<String> = (1..=50).map(|numero| format!("EVT-{numero:04}")).collect();
        assert_eq!(ids, esperados);
        assert_eq!(
            lista[0],
            proto::Evento {
                id: "EVT-0001".to_owned(),
                nombre: "Gala de Rock con Lago Atitlan #1".to_owned(),
                descripcion: "Evento ficticio de rock presentado por Lago Atitlan. \
                              Apertura de puertas dos horas antes. Generado para benchmark (id 1)."
                    .to_owned(),
                fecha: "2027-03-26T19:00:00Z".to_owned(),
                ubicacion: "Arena Norte, Ciudad de Guatemala".to_owned(),
            }
        );
    }
}
