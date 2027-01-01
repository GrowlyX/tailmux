//go:build !windows

package main

import (
	"context"
	"os"
)

// Only Windows has a service manager that talks to the process itself.
func isService() bool { return false }

func replaceFile(tmp, dst string) error { return os.Rename(tmp, dst) }

func runAsService(run func(context.Context) error) error { return run(context.Background()) }
