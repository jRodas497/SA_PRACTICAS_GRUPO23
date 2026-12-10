package ticketera.catalogo.grpc;

import io.grpc.Status;
import io.grpc.stub.StreamObserver;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.dao.DataIntegrityViolationException;
import ticketera.catalogo.application.CatalogoService;
import ticketera.catalogo.v1.ListarEventosRequest;
import ticketera.catalogo.v1.ListarEventosResponse;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

class CatalogoGrpcErrorTest {
    @Test
    void falloDeConexionDevuelveUnavailableSinDatosInternos() {
        comprobar(new DataAccessResourceFailureException("jdbc:postgresql://privado secreto"),
                Status.Code.UNAVAILABLE);
    }

    @Test
    void falloDeIntegridadDevuelveInternalSinSql() {
        comprobar(new DataIntegrityViolationException("INSERT INTO eventos datos privados"),
                Status.Code.INTERNAL);
    }

    @Test
    void falloInesperadoDevuelveInternalSinDetalles() {
        comprobar(new IllegalStateException("detalle privado"), Status.Code.INTERNAL);
    }

    @SuppressWarnings("unchecked")
    private void comprobar(RuntimeException error, Status.Code esperado) {
        var repository = mock(CatalogoService.class);
        when(repository.listar()).thenThrow(error);
        StreamObserver<ListarEventosResponse> observer = mock(StreamObserver.class);
        new CatalogoGrpcService(repository).listarEventos(ListarEventosRequest.getDefaultInstance(), observer);
        var captura = ArgumentCaptor.forClass(Throwable.class);
        verify(observer).onError(captura.capture());
        verify(observer, never()).onNext(any());
        verify(observer, never()).onCompleted();
        var estado = Status.fromThrowable(captura.getValue());
        assertEquals(esperado, estado.getCode());
        assertFalse(estado.getDescription().contains(error.getMessage()));
        assertNull(estado.getCause());
    }
}
