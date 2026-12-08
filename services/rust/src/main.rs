//! main arranca el servicio de consulta de eventos

use std::future::Future;
use std::io::{self, Write};
use std::process::ExitCode;
use std::time::Duration;

use eventos::config;
use eventos::eventos::Repositorio;
use eventos::proto::evento_service_server::EventoServiceServer;
use eventos::servicio::Servicio;
use eventos::servidor::{crear_salud, ejecutar};
use serde_json::{Value, json};
use tokio::net::TcpListener;
use tokio::signal::unix::{SignalKind, signal};
use tonic::transport::Server;

/// PLAZO_DE_CIERRE es el tiempo máximo que se espera a las solicitudes en curso al cerrar
const PLAZO_DE_CIERRE: Duration = Duration::from_secs(5);

/// main prepara el servidor gRPC, lo ejecuta hasta recibir una señal y sale con código 1 si falla
#[tokio::main]
async fn main() -> ExitCode {
    let config = match config::cargar(|nombre| std::env::var(nombre).ok()) {
        Ok(config) => config,
        Err(error) => return fallar("configuración inválida", json!({ "error": error })),
    };

    let repositorio = match Repositorio::cargar(&config.ruta_datos) {
        Ok(repositorio) => repositorio,
        Err(error) => {
            return fallar(
                "no se pudieron cargar los eventos",
                json!({ "error": error }),
            );
        }
    };

    let apagado = match preparar_apagado() {
        Ok(apagado) => apagado,
        Err(error) => {
            return fallar("fallo del servidor", json!({ "error": error.to_string() }));
        }
    };

    let escucha = match TcpListener::bind(("0.0.0.0", config.puerto)).await {
        Ok(escucha) => escucha,
        Err(error) => {
            return fallar(
                "no se pudo abrir el puerto",
                json!({ "puerto": config.puerto, "error": error.to_string() }),
            );
        }
    };

    let total = repositorio.total();
    let servicio = EventoServiceServer::new(Servicio::nuevo(repositorio));
    let (salud, servicio_de_salud) = crear_salud().await;
    let router = Server::builder()
        .add_service(servicio_de_salud)
        .add_service(servicio);
    registrar(
        "INFO",
        "servidor iniciado",
        json!({ "puerto": config.puerto, "rutaDatos": config.ruta_datos, "eventos": total }),
    );

    match ejecutar(escucha, router, salud, apagado, PLAZO_DE_CIERRE).await {
        Ok(()) => {
            registrar("INFO", "servidor detenido", json!({}));
            ExitCode::SUCCESS
        }
        Err(error) => fallar("fallo del servidor", json!({ "error": error })),
    }
}

/// preparar_apagado registra SIGINT y SIGTERM y devuelve un future que termina al recibir una
fn preparar_apagado() -> io::Result<impl Future<Output = ()>> {
    let mut interrupcion = signal(SignalKind::interrupt())?;
    let mut terminacion = signal(SignalKind::terminate())?;

    Ok(async move {
        tokio::select! {
            _ = interrupcion.recv() => {}
            _ = terminacion.recv() => {}
        }
    })
}

/// registrar escribe en la salida estándar una línea JSON con el nivel, el mensaje y los datos
fn registrar(nivel: &str, mensaje: &str, mut linea: Value) {
    linea["level"] = nivel.into();
    linea["msg"] = mensaje.into();
    let _ = writeln!(io::stdout(), "{linea}");
}

/// fallar registra un error y devuelve el código de salida de fallo
fn fallar(mensaje: &str, datos: Value) -> ExitCode {
    registrar("ERROR", mensaje, datos);
    ExitCode::FAILURE
}
