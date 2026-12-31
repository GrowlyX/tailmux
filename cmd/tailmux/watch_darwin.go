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
	followBinary(ctx, appBinary, serviceBinary, watchEvery, restart)
}

// followBinary updates dst whenever src changes, then calls restart. Its
// first look also finds an update from while the service was off.
func followBinary(ctx context.Context, src, dst string, every time.Duration, restart func()) {
	done, logged := "", ""
	for {
		if st, err := os.Stat(src); err == nil {
			if now := fmt.Sprint(st.ModTime().UnixNano(), "|", st.Size()); now != done {
				updated, err := updateServiceBinary(src, dst)
				if err == nil || errors.Is(err, errSignature) {
					done = now // anything else, like a full disk, may pass
				}
				if err != nil && err.Error() != logged {
					logged = err.Error()
					log.Printf("update: not using %s: %v", src, err)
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
		case <-time.After(every):
		}
	}
}

var errSignature = errors.New("it is not signed like the running one; if you trust it, run `sudo tailmux service install`")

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
		if exit := (*exec.ExitError)(nil); errors.As(err, &exit) && exit.Exited() {
			return false, fmt.Errorf("%w (%s)", errSignature, bytes.TrimSpace(out))
		}
		return false, fmt.Errorf("codesign: %w", err)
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
