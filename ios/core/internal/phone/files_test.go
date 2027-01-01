package phone

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tailcfg/peercap"

	"github.com/GrowlyX/tailmux/internal/lab"
	"github.com/GrowlyX/tailmux/internal/mux"
)

type filesReply struct {
	Waiting   []waitingFile
	Transfers []transfer
}

// ask sends the app's message and decodes the answer into out.
func ask(t *testing.T, f *Files, m *mux.Mux, method, path string, body, out any) {
	t.Helper()
	raw, _ := json.Marshal(body)
	msg, _ := json.Marshal(map[string]any{"method": method, "path": path, "body": json.RawMessage(raw)})
	r := f.Dispatch(t.Context(), m, msg)
	if r.Status != 200 {
		t.Fatalf("%s %s: %d %s", method, path, r.Status, r.Body)
	}
	if out != nil {
		if err := json.Unmarshal(r.Body, out); err != nil {
			t.Fatal(err)
		}
	}
}

func TestFiles(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("no Taildrop on Windows")
	}
	netns.SetEnabled(false)
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Minute)
	defer cancel()
	home := lab.NewTailnet(t, "home")
	// Lab nodes each have their own user; these caps stand in for "same owner".
	home.Control.SetGlobalAppCaps(tailcfg.PeerCapMap{peercap.FileSharingTarget: nil, peercap.FileSharingSend: nil})
	laptop, _ := home.Node(t, ctx, "laptop")
	llc, err := laptop.LocalClient()
	if err != nil {
		t.Fatal(err)
	}

	cfg := &mux.Config{StateDir: t.TempDir(), Hostname: "phone", Tailnets: []mux.TailnetConfig{{Name: "home", ControlURL: home.URL, Ephemeral: true}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := mux.New(cfg, mux.Options{})
	defer m.Close()
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	f, err := NewFiles(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()

	var self tailcfg.StableNodeID
	lab.Eventually(t, "the laptop can send to the phone", 30*time.Second, func() error {
		fts, err := llc.FileTargets(ctx)
		for _, ft := range fts {
			if strings.HasPrefix(ft.Node.Name, "phone.") {
				self = ft.Node.StableID
				return nil
			}
		}
		return fmt.Errorf("%d targets, %v", len(fts), err)
	})
	var laptopID string
	lab.Eventually(t, "the phone can send to the laptop", 30*time.Second, func() error {
		var fts []fileTarget
		ask(t, f, m, "GET", "file-targets", nil, &fts)
		for _, ft := range fts {
			if ft.Name == "laptop" && ft.Tailnet == "home" {
				laptopID = ft.ID
				return nil
			}
		}
		return fmt.Errorf("targets %+v", fts)
	})

	big := bytes.Repeat([]byte("0123456789abcdef"), 1<<18) // 4 MB
	push := func(name string, data []byte) {
		t.Helper()
		if err := llc.PushFile(ctx, self, int64(len(data)), name, bytes.NewReader(data)); err != nil {
			t.Fatal(err)
		}
	}
	idle := func(what string) (r filesReply) {
		t.Helper()
		lab.Eventually(t, what, 30*time.Second, func() error {
			r = filesReply{}
			ask(t, f, m, "GET", "files", nil, &r)
			for _, tr := range r.Transfers {
				if tr.State != "done" {
					return fmt.Errorf("%+v", tr)
				}
			}
			return nil
		})
		return r
	}

	// Received files wait until the app collects them, and one never
	// replaces another of the same name.
	os.WriteFile(filepath.Join(dir, "inbox", "photo.jpg"), []byte("older"), 0o600)
	push("photo.jpg", big)
	push("notes.txt", []byte("hi"))
	os.WriteFile(filepath.Join(dir, "inbox", ".env"), []byte("older"), 0o600)
	push(".env", []byte("A=1"))
	if r := idle("waiting files"); len(r.Waiting) != 3 || len(r.Transfers) != 0 {
		t.Fatalf("before collecting: %+v", r)
	}
	ask(t, f, m, "POST", "files/collect", nil, nil)
	ask(t, f, m, "POST", "files/collect", nil, nil) // must not fetch them twice
	if r := idle("collected"); len(r.Waiting) != 0 || len(r.Transfers) != 3 {
		t.Fatalf("after collecting: %+v", r)
	}
	for name, want := range map[string]string{"photo.jpg": "older", "photo (2).jpg": string(big), "notes.txt": "hi", ".env": "older", ".env (2)": "A=1"} {
		if got, err := os.ReadFile(filepath.Join(dir, "inbox", name)); string(got) != want {
			t.Errorf("inbox/%s: %d bytes, %v", name, len(got), err)
		}
	}

	// Sending: the app's copy goes away once it has been sent.
	out := filepath.Join(dir, "outbox", "1")
	os.Mkdir(out, 0o700)
	os.WriteFile(filepath.Join(out, "a b#1.bin"), big, 0o600)
	ask(t, f, m, "POST", "files/send", map[string]string{"tailnet": "home", "id": laptopID, "device": "laptop", "file": "1/a b#1.bin"}, nil)
	r := idle("sent")
	if last := r.Transfers[len(r.Transfers)-1]; last.Device != "laptop" || last.Moved != int64(len(big)) || last.Incoming {
		t.Errorf("sent: %+v", last)
	}
	rc, _, err := llc.GetWaitingFile(ctx, "a b#1.bin")
	if err != nil {
		t.Fatal(err)
	}
	defer rc.Close()
	if got, _ := io.ReadAll(rc); !bytes.Equal(got, big) {
		t.Errorf("the laptop got %d bytes", len(got))
	}
	lab.Eventually(t, "the outbox is empty", 5*time.Second, func() error {
		if _, err := os.Stat(out); !os.IsNotExist(err) {
			return fmt.Errorf("still there: %v", err)
		}
		return nil
	})

	// A tailnet that is off fails the transfer with a reason.
	os.Mkdir(out, 0o700)
	os.WriteFile(filepath.Join(out, "late.txt"), []byte("late"), 0o600)
	if err := m.SetEnabled(ctx, "home", false); err != nil {
		t.Fatal(err)
	}
	ask(t, f, m, "POST", "files/send", map[string]string{"tailnet": "home", "id": laptopID, "file": "1/late.txt"}, nil)
	lab.Eventually(t, "sending fails", 10*time.Second, func() error {
		ask(t, f, m, "GET", "files", nil, &r)
		if last := r.Transfers[len(r.Transfers)-1]; last.State != "failed" || last.Error != "home is off" {
			return fmt.Errorf("%+v", last)
		}
		return nil
	})
	for _, tr := range r.Transfers {
		ask(t, f, m, "POST", "files/cancel", map[string]int{"id": tr.ID}, nil)
	}
	if r := idle("cleared"); len(r.Transfers) != 0 {
		t.Errorf("still listed: %+v", r.Transfers)
	}
}

// The app names the file to send. Nothing outside outbox may leave.
func TestFilesStayInTheOutbox(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "config.json"), []byte("secret"), 0o600)
	os.MkdirAll(filepath.Join(dir, "outbox", "stale"), 0o700)
	f, err := NewFiles(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := os.Stat(filepath.Join(dir, "outbox", "stale")); !os.IsNotExist(err) {
		t.Error("a file from an earlier run is still in the outbox")
	}
	for _, file := range []string{"", "x", "../config.json", "./../config.json", "a/../../config.json", "/etc/passwd", "a/b/c", "missing/file"} {
		body, _ := json.Marshal(map[string]any{"method": "POST", "path": "files/send", "body": map[string]string{"tailnet": "home", "id": "n1", "file": file}})
		if r := f.Dispatch(t.Context(), nil, body); r.Status != 400 {
			t.Errorf("%q: %d %s", file, r.Status, r.Body)
		}
	}
	if n := len(f.transfers()); n != 0 {
		t.Errorf("%d transfers started", n)
	}
}

// A file that was cancelled or failed is still waiting in its tailnet. It
// must not be collected again until that is cleared.
func TestStoppedFileIsNotCollectedAgain(t *testing.T) {
	f, err := NewFiles(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	state := func(id int) string {
		for _, tr := range f.transfers() {
			if tr.ID == id {
				return tr.State
			}
		}
		return ""
	}
	moving := make(chan struct{})
	f.start(&transfer{Tailnet: "home", Name: "a", Incoming: true}, func(ctx context.Context, _ func(int64)) error {
		close(moving)
		<-ctx.Done()
		return ctx.Err()
	}, nil)
	<-moving
	f.drop(1)
	f.start(&transfer{Tailnet: "home", Name: "b", Incoming: true}, func(context.Context, func(int64)) error {
		return errors.New("disk full")
	}, nil)
	lab.Eventually(t, "b fails", 5*time.Second, func() error {
		if s := state(2); s != "failed" {
			return errors.New(s)
		}
		return nil
	})
	waiting := func() []waitingFile {
		return f.unhandled("home", func() ([]apitype.WaitingFile, error) {
			return []apitype.WaitingFile{{Name: "a"}, {Name: "b"}}, nil
		})
	}
	if s, w := state(1), waiting(); s != "cancelled" || len(w) != 0 {
		t.Errorf("a is %q; waiting: %+v", s, w)
	}
	f.drop(1)
	f.drop(2)
	if w := waiting(); len(w) != 2 || len(f.transfers()) != 0 {
		t.Errorf("clearing them doesn't allow another try: %+v, %+v", w, f.transfers())
	}
}

// A file can be collected between a tailnet listing it and the answer
// getting here. It must not be fetched a second time.
func TestFileCollectedWhileListingIsNotCollectedAgain(t *testing.T) {
	f, err := NewFiles(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	finish := make(chan struct{})
	f.start(&transfer{Tailnet: "home", Name: "a", Incoming: true}, func(context.Context, func(int64)) error {
		<-finish
		return nil
	}, nil)
	list := func() ([]apitype.WaitingFile, error) { return []apitype.WaitingFile{{Name: "a"}}, nil }
	if w := f.unhandled("home", func() ([]apitype.WaitingFile, error) {
		close(finish)
		f.running.Wait()
		return list()
	}); len(w) != 0 {
		t.Errorf("collected again: %+v", w)
	}
	// Another file of that name is a new one.
	if w := f.unhandled("home", list); len(w) != 1 {
		t.Errorf("a new file is not collected: %+v", w)
	}
}

func TestCancelTransfer(t *testing.T) {
	f, err := NewFiles(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	moving, stopped := make(chan struct{}), make(chan struct{})
	f.start(&transfer{Name: "a"}, func(ctx context.Context, _ func(int64)) error {
		close(moving)
		<-ctx.Done()
		close(stopped)
		return ctx.Err()
	}, nil)
	<-moving
	ran := false
	f.start(&transfer{Name: "b"}, func(context.Context, func(int64)) error { ran = true; return nil }, nil)
	f.drop(2)
	f.drop(1)
	<-stopped
	f.Close()
	if ran || len(f.transfers()) != 0 {
		t.Errorf("a cancelled transfer ran (%v) or is still listed", ran)
	}
}
