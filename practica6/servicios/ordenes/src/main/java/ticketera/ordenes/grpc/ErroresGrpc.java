package ticketera.ordenes.grpc;

import com.google.protobuf.Any;
import com.google.rpc.Code;
import com.google.rpc.ErrorInfo;
import com.google.rpc.Status;

import io.grpc.StatusRuntimeException;
import io.grpc.protobuf.StatusProto;

/** ErroresGrpc arma respuestas de error con google.rpc.Status y un detalle ErrorInfo, igual que Inventario */
public final class ErroresGrpc {

    /** DOMINIO es el domain de los ErrorInfo de la ticketera */
    public static final String DOMINIO = "ticketera.v1";

    /** ErroresGrpc es privado porque la clase solo tiene métodos estáticos */
    private ErroresGrpc() {
    }

    /** crear devuelve la excepción con el código, la razón estable y el mensaje */
    public static StatusRuntimeException crear(Code codigo, String razon, String mensaje) {
        ErrorInfo detalle = ErrorInfo.newBuilder().setDomain(DOMINIO).setReason(razon).build();
        return StatusProto.toStatusRuntimeException(Status.newBuilder()
                .setCode(codigo.getNumber())
                .setMessage(mensaje)
                .addDetails(Any.pack(detalle))
                .build());
    }
}
