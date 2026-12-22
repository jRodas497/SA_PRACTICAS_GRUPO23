package ticketera.plataforma.configuracion;

import java.lang.annotation.ElementType;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
import java.lang.annotation.Target;
import org.junit.jupiter.api.extension.ConditionEvaluationResult;
import org.junit.jupiter.api.extension.ExecutionCondition;
import org.junit.jupiter.api.extension.ExtendWith;
import org.junit.jupiter.api.extension.ExtensionContext;
import org.testcontainers.DockerClientFactory;
import org.testcontainers.junit.jupiter.Testcontainers;

/**
 * ConPostgres marca una clase que necesita PostgreSQL. Reemplaza a {@code @Testcontainers(disabledWithoutDocker = true)},
 * que en un agente sin Docker omitía la clase aunque hubiera un PostgreSQL disponible.
 */
@Target(ElementType.TYPE)
@Retention(RetentionPolicy.RUNTIME)
@ExtendWith(ConPostgres.Disponible.class)
@Testcontainers
public @interface ConPostgres {

    /** Disponible omite la clase solo si no hay servidor externo ni Docker */
    final class Disponible implements ExecutionCondition {

        @Override
        public ConditionEvaluationResult evaluateExecutionCondition(ExtensionContext contexto) {
            if (PostgresDelAgente.externo()) {
                return ConditionEvaluationResult.enabled("PostgreSQL externo de BD_PRUEBA_HOST");
            }
            return DockerClientFactory.instance().isDockerAvailable()
                    ? ConditionEvaluationResult.enabled("PostgreSQL en un contenedor")
                    : ConditionEvaluationResult.disabled("sin BD_PRUEBA_HOST ni Docker");
        }
    }
}
