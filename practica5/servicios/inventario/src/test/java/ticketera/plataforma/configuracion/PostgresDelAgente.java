package ticketera.plataforma.configuracion;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;
import org.testcontainers.postgresql.PostgreSQLContainer;

/**
 * PostgresDelAgente es el PostgreSQL real de las pruebas de integración. Con BD_PRUEBA_HOST usa el servidor que ya está
 * corriendo (el contenedor postgres del pod agente de Jenkins, donde no hay Docker) y crea en él una base propia por
 * clase de prueba; sin esa variable levanta un contenedor con Testcontainers, como en el equipo de cada integrante.
 */
public final class PostgresDelAgente extends PostgreSQLContainer {

    /** HOST es el servidor externo, o nulo si hay que levantar un contenedor */
    private static final String HOST = variable("BD_PRUEBA_HOST", null);

    /** PUERTO es el puerto del servidor externo */
    private static final int PUERTO = Integer.parseInt(variable("BD_PRUEBA_PUERTO", "5432"));

    /** USUARIO es el usuario del servidor externo, con permiso para crear bases */
    private static final String USUARIO = variable("BD_PRUEBA_USUARIO", "postgres");

    /** CONTRASENA solo importa si el servidor externo la pide; el del pod no la pide */
    private static final String CONTRASENA = variable("BD_PRUEBA_CONTRASENA", "sin-contrasena");

    /** base es la base propia de esta instancia en el servidor externo */
    private final String base = "prueba_" + UUID.randomUUID().toString().replace("-", "");

    /** creadas son las bases que esta instancia debe borrar del servidor externo */
    private final List<String> creadas = new CopyOnWriteArrayList<>();

    /** PostgresDelAgente usa la misma versión de PostgreSQL que el pod agente */
    public PostgresDelAgente() {
        super("postgres:18.7-alpine");
    }

    /** externo indica si las pruebas usan un servidor que ya está corriendo */
    static boolean externo() {
        return HOST != null;
    }

    /** nombreUnico evita choques entre clases que comparten el servidor externo y anota la base para borrarla */
    String nombreUnico(String nombre) {
        if (!externo()) {
            return nombre;
        }
        String unico = base + "_" + nombre;
        creadas.add(unico);
        return unico;
    }

    /** start crea la base propia en el servidor externo, o levanta el contenedor */
    @Override
    public void start() {
        if (externo()) {
            administrar("CREATE DATABASE " + base);
            creadas.add(base);
        } else {
            super.start();
        }
    }

    /** stop borra del servidor externo la base propia y las lógicas que crearon las pruebas, o detiene el contenedor */
    @Override
    public void stop() {
        if (externo()) {
            for (String creada : List.copyOf(creadas)) {
                administrar("DROP DATABASE IF EXISTS " + creada + " WITH (FORCE)");
            }
            creadas.clear();
        } else {
            super.stop();
        }
    }

    @Override
    public String getHost() {
        return externo() ? HOST : super.getHost();
    }

    @Override
    public Integer getMappedPort(int puertoOriginal) {
        return externo() ? Integer.valueOf(PUERTO) : super.getMappedPort(puertoOriginal);
    }

    @Override
    public String getJdbcUrl() {
        return externo() ? url(base) : super.getJdbcUrl();
    }

    @Override
    public String getDatabaseName() {
        return externo() ? base : super.getDatabaseName();
    }

    @Override
    public String getUsername() {
        return externo() ? USUARIO : super.getUsername();
    }

    @Override
    public String getPassword() {
        return externo() ? CONTRASENA : super.getPassword();
    }

    /** administrar ejecuta una sentencia en la base postgres del servidor externo */
    private static void administrar(String sql) {
        try (Connection conexion = DriverManager.getConnection(url("postgres"), USUARIO, CONTRASENA);
                Statement sentencia = conexion.createStatement()) {
            sentencia.execute(sql);
        } catch (SQLException falla) {
            throw new IllegalStateException("El PostgreSQL de pruebas " + HOST + ":" + PUERTO + " no ejecutó: " + sql,
                    falla);
        }
    }

    /** url arma la dirección JDBC de una base del servidor externo */
    private static String url(String nombre) {
        return "jdbc:postgresql://" + HOST + ":" + PUERTO + "/" + nombre;
    }

    /** variable lee una variable de entorno y trata la vacía como ausente */
    private static String variable(String nombre, String porDefecto) {
        String valor = System.getenv(nombre);
        return valor == null || valor.isBlank() ? porDefecto : valor;
    }
}
