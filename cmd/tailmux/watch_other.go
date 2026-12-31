//go:build !darwin

package main

import (
	"context"
	"time"

	"github.com/GrowlyX/tailmux/internal/update"
)

// watchBinary calls restart once an upgrade has replaced the binary.
func watchBinary(ctx context.Context, invoked string, restart func()) {
	update.WatchExecutable(ctx, invoked, 15*time.Second, restart)
}
