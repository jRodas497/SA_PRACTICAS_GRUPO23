//! servidor controla el ciclo de vida del servidor gRPC

use std::future::Future;
use std::time::Duration;

use tokio::net::TcpListener;
use tokio::sync::oneshot;
use tokio::task::JoinError;
use tokio::time::timeout;
use tonic::transport::server::{Router, TcpIncoming};

/// ejecutar atiende solicitudes hasta el aviso de apagado y corta el servidor si se supera el plazo
pub async fn ejecutar(
    escucha: TcpListener,
    router: Router,
    apagado: impl Future<Output = ()>,
    plazo: Duration,
) -> Result<(), String> {
    let entrada = TcpIncoming::from(escucha).with_nodelay(Some(true));
    let (cerrar, cierre) = oneshot::channel::<()>();
    let mut atencion = tokio::spawn(router.serve_with_incoming_shutdown(entrada, async {
        let _ = cierre.await;
    }));

    tokio::select! {
        fin = &mut atencion => return interpretar(fin),
        () = apagado => {}
    }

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
