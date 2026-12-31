package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"strings"
	"time"

	"github.com/GrowlyX/tailmux/internal/update"
)

const watchEvery = 15 * time.Second

// watchBinary calls restart once an upgrade has replaced the binary. The
// app's service runs from its own copy, which follows the one in the app.
func watchBinary(ctx context.Context, invoked string, restart func()) {
	if invoked != serviceBinary {
		update.WatchExecutable(ctx, invoked, watchEvery, restart)
		return
	}
	// The first look also finds an update from while the service was off.
	for tried := ""; ; {
		if st, err := os.Stat(appBinary); err == nil {
			if now := fmt.Sprint(st.ModTime().UnixNano(), "|", st.Size()); now != tried {
				tried = now
				updated, err := updateServiceBinary(appBinary, serviceBinary)
				if err != nil {
					log.Printf("update: not using the binary in %s: %v", appPath, err)
				}
				if updated {
					restart()
					return
				}
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(watchEvery):
		}
	}
}

// updateServiceBinary replaces the service's binary dst with the app's, src,
// if that differs and is signed like dst. Without that check, whoever can
// change the app would choose what runs as root. A build without a
// certificate only matches itself, so it needs a new `service install`.
func updateServiceBinary(src, dst string) (bool, error) {
	// Check the copy, which nobody but root can change after the check. It
	// stays private until then: src may be a link to a file of root's.
	tmp := dst + ".update"
	defer os.Remove(tmp)
	if err := copyFile(src, tmp, 0o600); err != nil {
		return false, err
	}
	same, err := sameFile(tmp, dst)
	if same || err != nil {
		return false, err
	}
	out, err := exec.Command("/usr/bin/codesign", "--display", "--requirements", "-", dst).Output()
	if err != nil {
		return false, fmt.Errorf("signature of %s: %w", dst, err)
	}
	_, requirement, ok := strings.Cut(string(out), "designated => ")
	if !ok {
		return false, fmt.Errorf("%s has no signature", dst)
	}
	if out, err := exec.Command("/usr/bin/codesign", "--verify", "--strict", "--test-requirement", "="+requirement, tmp).CombinedOutput(); err != nil {
		return false, errors.New("it is not signed like the running one (" + string(bytes.TrimSpace(out)) + "); if you trust it, run `sudo tailmux service install`")
	}
	if err := os.Chmod(tmp, 0o755); err != nil {
		return false, err
	}
	if err := replaceFile(tmp, dst); err != nil {
		return false, err
	}
	return true, nil
}

func sameFile(a, b string) (bool, error) {
	x, err := os.ReadFile(a)
	if err != nil {
		return false, err
	}
	y, err := os.ReadFile(b)
	return bytes.Equal(x, y), err
}
