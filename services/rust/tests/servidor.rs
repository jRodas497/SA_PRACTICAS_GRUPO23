//! servidor prueba el ciclo de vida del servidor con un cliente gRPC real

use std::time::{Duration, Instant};

use eventos::eventos::Repositorio;
use eventos::proto;
use eventos::proto::evento_service_client::EventoServiceClient;
use eventos::proto::evento_service_server::{EventoService, EventoServiceServer};
use eventos::servicio::Servicio;
use eventos::servidor::{crear_salud, ejecutar};
use tokio::net::TcpListener;
use tokio::sync::{mpsc, oneshot};
use tokio::task::JoinHandle;
use tokio::time::{sleep, timeout};
use tonic::transport::server::TcpIncoming;
use tonic::transport::{Channel, Server};
use tonic::{Code, Request, Response, Status, Streaming};
use tonic_health::pb::health_check_response::ServingStatus;
use tonic_health::pb::health_client::HealthClient;
use tonic_health::pb::{HealthCheckRequest, HealthCheckResponse};

/// RUTA_DATASET es la ubicación del JSON compartido
const RUTA_DATASET: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../data/eventos.json");

/// ESPERA_MAXIMA es el tiempo límite de cada operación de las pruebas
const ESPERA_MAXIMA: Duration = Duration::from_secs(5);

/// SERVICIO_DE_EVENTOS es el nombre que el contrato exige en el health check
const SERVICIO_DE_EVENTOS: &str = "ticketera.v1.EventoService";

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
    let (salud, servicio_de_salud) = crear_salud().await;
    let router = Server::builder()
        .add_service(servicio_de_salud)
        .add_service(EventoServiceServer::new(implementacion));
    let (apagar, apagado) = oneshot::channel::<()>();
    let apagado = async {
        let _ = apagado.await;
    };
    let resultado = tokio::spawn(ejecutar(escucha, router, salud, apagado, plazo));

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

/// conectar_salud crea un cliente real del health check
async fn conectar_salud(url: String) -> HealthClient<Channel> {
    let canal = Channel::from_shared(url).unwrap().connect().await.unwrap();
    HealthClient::new(canal)
}

/// pedido arma la consulta de salud de un nombre
fn pedido(nombre: &str) -> HealthCheckRequest {
    HealthCheckRequest {
        service: nombre.to_owned(),
    }
}

/// revisar_estado comprueba que Health/Check informe el estado esperado para los dos nombres
async fn revisar_estado(cliente: &mut HealthClient<Channel>, esperado: ServingStatus) {
    for nombre in ["", SERVICIO_DE_EVENTOS] {
        let respuesta = cliente.check(pedido(nombre)).await.unwrap();
        assert_eq!(respuesta.into_inner().status(), esperado, "{nombre:?}");
    }
}

/// revisar_desconocido comprueba que un nombre sin registrar responda NOT_FOUND
async fn revisar_desconocido(cliente: &mut HealthClient<Channel>) {
    let error = cliente.check(pedido("otro")).await.unwrap_err();
    assert_eq!(error.code(), Code::NotFound);
}

/// recibir_estado comprueba que el siguiente aviso de Health/Watch sea el esperado
async fn recibir_estado(observador: &mut Streaming<HealthCheckResponse>, esperado: ServingStatus) {
    let respuesta = timeout(ESPERA_MAXIMA, observador.message())
        .await
        .expect("Watch no avisó a tiempo")
        .unwrap()
        .expect("Watch terminó sin avisar");

    assert_eq!(respuesta.status(), esperado);
}

/// salud_antes_de_estar_listo revisa los dos nombres en NOT_SERVING y el rechazo de un desconocido
#[tokio::test]
async fn salud_antes_de_estar_listo() {
    let escucha = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", escucha.local_addr().unwrap());
    let (_salud, servicio_de_salud) = crear_salud().await;
    let atencion = tokio::spawn(
        Server::builder()
            .add_service(servicio_de_salud)
            .serve_with_incoming(TcpIncoming::from(escucha)),
    );
    let mut cliente = conectar_salud(url).await;

    revisar_estado(&mut cliente, ServingStatus::NotServing).await;
    revisar_desconocido(&mut cliente).await;

    atencion.abort();
}

/// salud_durante_el_ciclo revisa que se informe SERVING al ejecutar y NOT_SERVING al iniciar el apagado
#[tokio::test]
async fn salud_durante_el_ciclo() {
    let servicio = Servicio::nuevo(Repositorio::cargar(RUTA_DATASET).unwrap());
    let (url, apagar, resultado) = iniciar(servicio, ESPERA_MAXIMA * 10).await;
    let mut cliente = conectar_salud(url).await;

    revisar_estado(&mut cliente, ServingStatus::Serving).await;
    revisar_desconocido(&mut cliente).await;

    let mut observadores = Vec::new();
    for nombre in ["", SERVICIO_DE_EVENTOS] {
        let mut observador = cliente.watch(pedido(nombre)).await.unwrap().into_inner();
        recibir_estado(&mut observador, ServingStatus::Serving).await;
        observadores.push(observador);
    }

    apagar.send(()).unwrap();
    for observador in &mut observadores {
        recibir_estado(observador, ServingStatus::NotServing).await;
    }

    drop(observadores);
    esperar_cierre(resultado).await;
}
