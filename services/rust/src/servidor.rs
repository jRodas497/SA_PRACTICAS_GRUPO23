//! servidor controla el ciclo de vida del servidor gRPC

use std::future::Future;
use std::time::Duration;

use tokio::net::TcpListener;
use tokio::sync::oneshot;
use tokio::task::JoinError;
use tokio::time::timeout;
use tonic::transport::server::{Router, TcpIncoming};
use tonic_health::ServingStatus;
use tonic_health::pb::health_server::{Health, HealthServer};
use tonic_health::server::{HealthReporter, health_reporter};

use crate::proto::evento_service_server::SERVICE_NAME;

/// crear_salud prepara el health check estándar con los dos nombres en NOT_SERVING
pub async fn crear_salud() -> (HealthReporter, HealthServer<impl Health>) {
    let (salud, servicio) = health_reporter();
    marcar_salud(&salud, ServingStatus::NotServing).await;
    (salud, servicio)
}

/// marcar_salud asigna el mismo estado al nombre global y al servicio de eventos
async fn marcar_salud(salud: &HealthReporter, estado: ServingStatus) {
    salud.set_service_status("", estado).await;
    salud.set_service_status(SERVICE_NAME, estado).await;
}

/// ejecutar marca el servicio como listo, atiende hasta el aviso de apagado y lo corta si se supera el plazo
pub async fn ejecutar(
    escucha: TcpListener,
    router: Router,
    salud: HealthReporter,
    apagado: impl Future<Output = ()>,
    plazo: Duration,
) -> Result<(), String> {
    marcar_salud(&salud, ServingStatus::Serving).await;
    let entrada = TcpIncoming::from(escucha).with_nodelay(Some(true));
    let (cerrar, cierre) = oneshot::channel::<()>();
    let mut atencion = tokio::spawn(router.serve_with_incoming_shutdown(entrada, async {
        let _ = cierre.await;
    }));

    tokio::select! {
        fin = &mut atencion => return interpretar(fin),
        () = apagado => {}
    }

    marcar_salud(&salud, ServingStatus::NotServing).await;
    let _ = cerrar.send(());
    match timeout(plazo, &mut atencion).await {
        Ok(fin) => interpretar(fin),
        Err(_) => {
            atencion.abort();
            let _ = atencion.await;
            Ok(())
        }
    }
}

/// interpretar describe el fallo con el que terminó el servidor, si hubo alguno
fn interpretar(fin: Result<Result<(), tonic::transport::Error>, JoinError>) -> Result<(), String> {
    match fin {
        Ok(Ok(())) => Ok(()),
        Ok(Err(error)) => Err(format!("el servidor dejó de atender: {error:?}")),
        Err(error) => Err(format!("el servidor se interrumpió: {error}")),
    }
}
