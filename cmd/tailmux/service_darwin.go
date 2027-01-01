package main

import (
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/GrowlyX/tailmux/internal/mux"
	"github.com/GrowlyX/tailmux/internal/update"
)

const (
	darwinLabel   = "com.github.growlyx.tailmux"
	darwinLog     = "/Library/Logs/tailmux.log"
	brewPrefix    = "/opt/homebrew"
	defaultPrefix = "/usr/local"

	// The formula used to put the menu bar app here.
	formulaApp = "/Applications/TailmuxBar.app"

	daemonStopTimeout = 30 * time.Second

	appBinary = appPath + "/Contents/MacOS/tailmux"

	// The daemon runs as root, so it runs from a copy that only root can
	// change. Any admin user can change the app without a password.
	serviceBinary = update.ServiceBinary
)

// Homebrew's names for the daemon that `sudo brew services` starts.
var brewLabels = []string{"sh.brew.tailmux", "homebrew.mxcl.tailmux"}

func daemonPlist(label string) string {
	return filepath.Join("/Library/LaunchDaemons", label+".plist")
}

func configIn(prefix string) string { return filepath.Join(prefix, "etc/tailmux/config.json") }

// systemPrefix is Homebrew's prefix when a formula install left its config
// there, so its tailnets and logins carry over.
func systemPrefix() string {
	if _, err := os.Stat(configIn(brewPrefix)); err == nil {
		return brewPrefix
	}
	return defaultPrefix
}

func systemConfigPath() string { return configIn(systemPrefix()) }

func systemStateDir() string { return filepath.Join(systemPrefix(), "var/lib/tailmux") }

func privileged() bool { return os.Geteuid() == 0 }

// serviceUser is who installs the service: whoever ran sudo, else whoever
// is logged in at the screen (the app asks for the password itself).
func serviceUser() (int, error) {
	if uid, err := strconv.Atoi(os.Getenv("SUDO_UID")); err == nil {
		return uid, nil
	}
	return owner("/dev/console")
}

func owner(path string) (int, error) {
	fi, err := os.Stat(path)
	if err != nil {
		return 0, err
	}
	return int(fi.Sys().(*syscall.Stat_t).Uid), nil
}

// shareConfig lets the user's CLI read a root-owned config, which is
// private to its owner. The daemon keeps that owner when it saves.
func shareConfig(config string, uid int) error {
	if current, err := owner(config); err != nil || current != 0 {
		return err
	}
	return os.Chown(config, uid, -1)
}

// takeOverConfig gets a config ready that may be older than the service: the
// Homebrew formula's. That one starts out in proxy mode, so the first install
// turns TUN mode on, as in a new config. Later ones leave that to the user.
// Logins in a state_dir of its own are copied to stateDir, as those of a
// user's config are: root shouldn't write where the user can put links.
func takeOverConfig(path, stateDir, home string, first bool) error {
	c, err := mux.ReadConfig(path)
	if err != nil {
		return err
	}
	turnOn, move := first && !c.TUN.Enabled, c.StateDir != ""
	if !turnOn && !move {
		return nil
	}
	if move {
		c.PinStates()
		if err := copyLogins(c, home, stateDir); err != nil {
			return fmt.Errorf("copy logins: %w", err)
		}
		fmt.Printf("logins from %s are now in %s\n", c.StateDir, stateDir)
		c.StateDir = ""
	}
	if turnOn {
		c.TUN.Enabled = true
		fmt.Printf("turned TUN mode on in %s\n", path)
	}
	return c.Save(path)
}

func launchDaemon(bin, config, stateDir string) string {
	return fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>%s</string>
	<key>ProgramArguments</key>
	<array>
		<string>%s</string>
		<string>up</string>
		<string>-config</string>
		<string>%s</string>
		<string>-state-dir</string>
		<string>%s</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>StandardOutPath</key>
	<string>%[5]s</string>
	<key>StandardErrorPath</key>
	<string>%[5]s</string>
</dict>
</plist>
`, darwinLabel, bin, config, stateDir, darwinLog)
}

func serviceInstall() error {
	if !privileged() {
		return fmt.Errorf("run as root: sudo tailmux service install")
	}
	bin, err := os.Executable()
	if err != nil {
		return err
	}
	if bin, err = filepath.EvalSymlinks(bin); err != nil {
		return err
	}
	if !strings.HasPrefix(bin, appPath+"/") {
		return fmt.Errorf("only %s can install the service (this is %s); for the Homebrew formula use `sudo brew services start tailmux`", appPath, bin)
	}
	// launchd can refuse a quarantined binary even after the user has
	// allowed the app itself in System Settings.
	if out, err := exec.Command("/usr/bin/xattr", "-dr", "com.apple.quarantine", appPath).CombinedOutput(); err != nil {
		return fmt.Errorf("unquarantine %s: %v: %s", appPath, err, out)
	}
	if bin, err = installBinary(serviceBinary); err != nil {
		return err
	}
	config, stateDir := systemConfigPath(), systemStateDir()
	uid, err := serviceUser()
	if err != nil {
		return err
	}
	u, err := user.LookupId(strconv.Itoa(uid))
	if err != nil {
		return err
	}
	if err := seedSystemConfig(config, stateDir, u.HomeDir); err != nil {
		return err
	}
	plist := daemonPlist(darwinLabel)
	_, err = os.Stat(plist)
	if err := takeOverConfig(config, stateDir, u.HomeDir, os.IsNotExist(err)); err != nil {
		return err
	}
	if err := shareConfig(config, uid); err != nil {
		return err
	}
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return err
	}
	for _, label := range append(brewLabels, darwinLabel) {
		if err := removeDaemon(label); err != nil {
			return err
		}
	}
	exec.Command("/usr/bin/pkill", "-f", formulaApp+"/Contents/MacOS/").Run()
	if err := os.RemoveAll(formulaApp); err != nil {
		return err
	}
	if err := os.WriteFile(plist, []byte(launchDaemon(bin, config, stateDir)), 0o644); err != nil {
		return err
	}
	if out, err := exec.Command("launchctl", "bootstrap", "system", plist).CombinedOutput(); err != nil {
		return fmt.Errorf("launchctl bootstrap: %v: %s", err, out)
	}
	fmt.Printf("tailmux is running as a service (config %s)\n", config)
	return nil
}

func serviceInstalled() bool {
	_, err := os.Stat(daemonPlist(darwinLabel))
	return err == nil
}

func daemonLoaded(label string) bool {
	return exec.Command("launchctl", "print", "system/"+label).Run() == nil
}

func removeDaemon(label string) error {
	if daemonLoaded(label) {
		// bootout can return, even with an error, while the daemon still
		// stops. macOS 15 has no --wait: https://github.com/pingdotgg/t3code/issues/11995
		out, err := exec.Command("launchctl", "bootout", "system/"+label).CombinedOutput()
		for deadline := time.Now().Add(daemonStopTimeout); daemonLoaded(label); time.Sleep(200 * time.Millisecond) {
			if time.Now().After(deadline) {
				return fmt.Errorf("launchctl bootout %s: still loaded: %v: %s", label, err, out)
			}
		}
	}
	if err := os.Remove(daemonPlist(label)); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}

func serviceUninstall() error {
	if !privileged() {
		return fmt.Errorf("run as root: sudo tailmux service uninstall")
	}
	if err := removeDaemon(darwinLabel); err != nil {
		return err
	}
	if err := os.Remove(serviceBinary); err != nil && !os.IsNotExist(err) {
		return err
	}
	fmt.Printf("service removed; %s and %s are kept\n", systemConfigPath(), systemStateDir())
	return nil
}

func serviceStatus() error {
	if daemonLoaded(darwinLabel) {
		fmt.Println("installed, running")
	} else {
		fmt.Println("not installed")
	}
	return nil
}
