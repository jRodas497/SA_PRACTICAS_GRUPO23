//! servidor prueba el ciclo de vida del servidor con un cliente gRPC real

use std::time::{Duration, Instant};

use eventos::eventos::Repositorio;
use eventos::proto;
use eventos::proto::evento_service_client::EventoServiceClient;
use eventos::proto::evento_service_server::{EventoService, EventoServiceServer};
use eventos::servicio::Servicio;
use eventos::servidor::ejecutar;
use tokio::net::TcpListener;
use tokio::sync::{mpsc, oneshot};
use tokio::task::JoinHandle;
use tokio::time::{sleep, timeout};
use tonic::transport::Server;
use tonic::{Request, Response, Status};

/// RUTA_DATASET es la ubicación del JSON compartido
const RUTA_DATASET: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../data/eventos.json");

/// ESPERA_MAXIMA es el tiempo límite de cada operación de las pruebas
const ESPERA_MAXIMA: Duration = Duration::from_secs(5);

/// ServicioLento simula una consulta que tarda mucho más que el plazo de cierre
struct ServicioLento {
    iniciado: mpsc::Sender<()>,
}

#[tonic::async_trait]
impl EventoService for ServicioLento {
    /// obtener_evento avisa que recibió la solicitud y demora la respuesta
    async fn obtener_evento(
        &self,
        _solicitud: Request<proto::ObtenerEventoRequest>,
    ) -> Result<Response<proto::Evento>, Status> {
        self.iniciado.send(()).await.unwrap();
        sleep(ESPERA_MAXIMA * 10).await;
        Ok(Response::new(proto::Evento::default()))
    }

    /// listar_eventos responde que no está implementado
    async fn listar_eventos(
        &self,
        _solicitud: Request<proto::ListarEventosRequest>,
    ) -> Result<Response<proto::ListarEventosResponse>, Status> {
        Err(Status::unimplemented("sin listado"))
    }
}

/// iniciar levanta el servidor en un puerto libre y devuelve su URL, el apagado y el resultado
async fn iniciar(
    implementacion: impl EventoService,
    plazo: Duration,
) -> (String, oneshot::Sender<()>, JoinHandle<Result<(), String>>) {
    let escucha = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", escucha.local_addr().unwrap());
    let router = Server::builder().add_service(EventoServiceServer::new(implementacion));
    let (apagar, apagado) = oneshot::channel::<()>();
    let apagado = async {
        let _ = apagado.await;
    };
    let resultado = tokio::spawn(ejecutar(escucha, router, apagado, plazo));

    (url, apagar, resultado)
}

/// esperar_cierre revisa que ejecutar termine sin error dentro del tiempo límite
async fn esperar_cierre(resultado: JoinHandle<Result<(), String>>) {
    let fin = timeout(ESPERA_MAXIMA, resultado)
        .await
        .expect("ejecutar no terminó a tiempo")
        .unwrap();

    assert_eq!(fin, Ok(()));
}

/// atiende_los_dos_metodos_y_se_apaga revisa las llamadas reales y el cierre ordenado
#[tokio::test]
async fn atiende_los_dos_metodos_y_se_apaga() {
    let servicio = Servicio::nuevo(Repositorio::cargar(RUTA_DATASET).unwrap());
    let (url, apagar, resultado) = iniciar(servicio, ESPERA_MAXIMA * 10).await;
    let mut cliente = EventoServiceClient::connect(url).await.unwrap();

    let solicitud = proto::ObtenerEventoRequest {
        id: "EVT-0001".to_owned(),
    };
    let evento = cliente.obtener_evento(solicitud).await.unwrap();
    assert_eq!(evento.into_inner().id, "EVT-0001");

    let lista = cliente
        .listar_eventos(proto::ListarEventosRequest {})
        .await
        .unwrap();
    assert_eq!(lista.into_inner().eventos.len(), 50);

    apagar.send(()).unwrap();
    esperar_cierre(resultado).await;
}

/// una_llamada_lenta_no_impide_el_cierre revisa que se corte la espera al cumplirse el plazo
#[tokio::test]
async fn una_llamada_lenta_no_impide_el_cierre() {
    let plazo = Duration::from_millis(200);
    let (iniciado, mut aviso) = mpsc::channel(1);
    let (url, apagar, resultado) = iniciar(ServicioLento { iniciado }, plazo).await;
    let mut cliente = EventoServiceClient::connect(url).await.unwrap();
    let llamada = tokio::spawn(async move {
        let solicitud = proto::ObtenerEventoRequest {
            id: "EVT-0001".to_owned(),
        };
        cliente.obtener_evento(solicitud).await
    });
    timeout(ESPERA_MAXIMA, aviso.recv())
        .await
        .expect("la solicitud no llegó al servidor")
        .unwrap();

    let inicio = Instant::now();
    apagar.send(()).unwrap();
    esperar_cierre(resultado).await;

    assert!(inicio.elapsed() >= plazo);
    llamada.abort();
}
