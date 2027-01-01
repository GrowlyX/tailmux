//go:build !linux && !windows && !darwin

package main

import (
	"fmt"
	"os"
)

func systemConfigPath() string {
	if defaultConfig != "" {
		return defaultConfig
	}
	return "/usr/local/etc/tailmux/config.json"
}

func privileged() bool { return os.Geteuid() == 0 }

func serviceInstalled() bool { return false }

func serviceInstall() error {
	return fmt.Errorf("no service support on this system")
}

func serviceUninstall() error {
	return fmt.Errorf("no service support on this system")
}

func serviceStatus() error {
	return fmt.Errorf("no service support on this system")
}
