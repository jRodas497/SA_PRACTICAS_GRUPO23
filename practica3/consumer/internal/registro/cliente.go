// Package registro es un cliente mínimo de la API compatible con Confluent de Apicurio
// (SCHEMA_REGISTRY_URL = http://apicurio-registry:8080/apis/ccompat/v7). Solo lee: el consumidor nunca
// registra esquemas; eso lo hace la instalación
package registro

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// ErrNoEncontrado indica que el Registry respondió 404: el id, el subject o la versión no existen
var ErrNoEncontrado = errors.New("no está en el Registry")

const tipoContenido = "application/vnd.schemaregistry.v1+json"

// Cliente llama al Registry por HTTP. Es seguro para uso concurrente
type Cliente struct {
	base string
	http *http.Client
}

// Nuevo crea un cliente para la URL base de la API compatible, por ejemplo
// http://apicurio-registry:8080/apis/ccompat/v7. espera limita cada llamada
func Nuevo(base string, espera time.Duration) *Cliente {
	return &Cliente{base: strings.TrimRight(base, "/"), http: &http.Client{Timeout: espera}}
}

// EsquemaPorID devuelve el texto del esquema con ese id: GET /schemas/ids/{id}. Es el esquema con que se
// escribió un mensaje (los bytes 1 a 4 del formato de Confluent)
func (c *Cliente) EsquemaPorID(ctx context.Context, id int) (string, error) {
	var r struct {
		Schema string `json:"schema"`
	}
	if err := c.llamar(ctx, http.MethodGet, fmt.Sprintf("/schemas/ids/%d", id), nil, &r); err != nil {
		return "", err
	}
	if r.Schema == "" {
		return "", fmt.Errorf("el Registry devolvió vacío el esquema id %d", id)
	}
	return r.Schema, nil
}

// IDDeEsquema busca el id de un esquema que ya está registrado en el subject: POST /subjects/{subject}.
// No registra nada; si no está, devuelve ErrNoEncontrado
func (c *Cliente) IDDeEsquema(ctx context.Context, subject, esquema string) (int, error) {
	cuerpo, err := json.Marshal(map[string]string{"schema": esquema})
	if err != nil {
		return 0, err
	}
	var r struct {
		ID int `json:"id"`
	}
	if err := c.llamar(ctx, http.MethodPost, "/subjects/"+url.PathEscape(subject), cuerpo, &r); err != nil {
		return 0, err
	}
	if r.ID <= 0 {
		return 0, fmt.Errorf("el Registry no devolvió un id válido para el subject %s", subject)
	}
	return r.ID, nil
}

func (c *Cliente) llamar(ctx context.Context, metodo, ruta string, cuerpo []byte, destino any) error {
	var lector io.Reader
	if cuerpo != nil {
		lector = bytes.NewReader(cuerpo)
	}
	req, err := http.NewRequestWithContext(ctx, metodo, c.base+ruta, lector)
	if err != nil {
		return err
	}
	req.Header.Set("Accept", tipoContenido)
	if cuerpo != nil {
		req.Header.Set("Content-Type", tipoContenido)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return fmt.Errorf("%s %s: %w", metodo, ruta, err)
	}
	defer resp.Body.Close()
	datos, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return fmt.Errorf("%s %s: leer la respuesta: %w", metodo, ruta, err)
	}
	switch resp.StatusCode {
	case http.StatusOK:
		if err := json.Unmarshal(datos, destino); err != nil {
			return fmt.Errorf("%s %s: respuesta que no es JSON: %w", metodo, ruta, err)
		}
		return nil
	case http.StatusNotFound:
		return fmt.Errorf("%w: %s %s: %s", ErrNoEncontrado, metodo, ruta, mensaje(datos))
	default:
		return fmt.Errorf("%s %s respondió %d: %s", metodo, ruta, resp.StatusCode, mensaje(datos))
	}
}

// mensaje saca el error_code y el message del cuerpo de error del Registry, o un trozo del cuerpo
func mensaje(datos []byte) string {
	var e struct {
		Codigo  int    `json:"error_code"`
		Mensaje string `json:"message"`
	}
	if json.Unmarshal(datos, &e) == nil && e.Mensaje != "" {
		return fmt.Sprintf("%d %s", e.Codigo, e.Mensaje)
	}
	texto := strings.TrimSpace(string(datos))
	if len(texto) > 200 {
		texto = texto[:200] + "…"
	}
	return texto
}
