package ejemplo

import "testing"

// TestPasa verifica un caso que siempre pasa
func TestPasa(t *testing.T) {
	t.Run("sub", func(t *testing.T) {})
}

// TestOmite verifica un caso que se omite
func TestOmite(t *testing.T) {
	t.Skip("necesita Docker")
}

// TestFalla verifica un caso que siempre falla
func TestFalla(t *testing.T) {
	t.Fatalf("resultado inesperado <1> & \"2\"")
}
