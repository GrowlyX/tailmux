package phone

import (
	"errors"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// LoadConfig is mux.LoadConfig, but a config without tailnets is fine.
// Removing the last one in the app saves such a config, and the app can
// only add another through a running tailmux.
func LoadConfig(path string) (*mux.Config, error) {
	cfg, err := mux.LoadConfig(path)
	if errors.Is(err, mux.ErrNoTailnets) {
		return cfg, nil
	}
	return cfg, err
}
