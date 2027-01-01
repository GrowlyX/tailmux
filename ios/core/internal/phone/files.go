package phone

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"

	"tailscale.com/client/local"
	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/tailcfg"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// Files sends and receives files with Taildrop. Files are too big for the
// app's messages to its tunnel, so they pass through two folders both can
// open: what arrived goes to inbox, and the app puts what to send in outbox,
// each file in a folder of its own.
//
// One file moves at a time and none is ever held in memory, which the
// packet tunnel has little of.
type Files struct {
	inbox, outbox *os.Root
	slot          chan struct{}
	running       sync.WaitGroup
	ctx           context.Context
	cancel        context.CancelFunc

	mu     sync.Mutex
	lastID int
	list   []*transfer
}

type transfer struct {
	ID       int    `json:"id"`
	Tailnet  string `json:"tailnet"`
	Name     string `json:"name"`
	Device   string `json:"device,omitempty"` // where it goes; empty for a received file
	Incoming bool   `json:"incoming"`
	Size     int64  `json:"size"`
	Moved    int64  `json:"moved"`
	State    string `json:"state"` // waiting, moving, done, failed or cancelled
	Error    string `json:"error,omitempty"`

	cancel context.CancelFunc
}

type waitingFile struct {
	Tailnet string `json:"tailnet"`
	Name    string `json:"name"`
	Size    int64  `json:"size"`
}

type fileTarget struct {
	Tailnet string `json:"tailnet"`
	ID      string `json:"id"`
	Name    string `json:"name"`
	OS      string `json:"os,omitempty"`
	Online  bool   `json:"online"`
}

// NewFiles keeps its folders in dir. Transfers don't outlive the process,
// so whatever an earlier one left half done is removed.
func NewFiles(dir string) (*Files, error) {
	open := func(name string) (*os.Root, error) {
		p := filepath.Join(dir, name)
		if err := os.MkdirAll(p, 0o700); err != nil {
			return nil, err
		}
		return os.OpenRoot(p)
	}
	if err := os.RemoveAll(filepath.Join(dir, "outbox")); err != nil {
		return nil, err
	}
	in, err := open("inbox")
	if err != nil {
		return nil, err
	}
	out, err := open("outbox")
	if err != nil {
		in.Close()
		return nil, err
	}
	f := &Files{inbox: in, outbox: out, slot: make(chan struct{}, 1)}
	f.ctx, f.cancel = context.WithCancel(context.Background())
	if err := in.RemoveAll(partial); err != nil {
		f.Close()
		return nil, err
	}
	return f, nil
}

// partial is where a file grows until it is complete. The app skips it.
const partial = ".partial"

// Close stops the transfers and waits for them.
func (f *Files) Close() {
	f.cancel()
	f.running.Wait()
	f.inbox.Close()
	f.outbox.Close()
}

// Dispatch answers the file requests and leaves the rest to [Dispatch].
func (f *Files) Dispatch(ctx context.Context, m *mux.Mux, msg []byte) reply {
	var r request
	if len(msg) > 65536 || json.Unmarshal(msg, &r) != nil {
		return reply{400, []byte("Invalid message")}
	}
	switch r.Method + " " + r.Path {
	case "GET files":
		return jsonReply(map[string]any{"waiting": f.waiting(ctx, m), "transfers": f.transfers()})
	case "GET file-targets":
		return jsonReply(targets(ctx, m))
	case "POST files/collect":
		for _, w := range f.waiting(ctx, m) {
			f.receive(m, w)
		}
		return reply{200, []byte("{}")}
	case "POST files/send":
		var s struct{ Tailnet, ID, Device, File string }
		if json.Unmarshal(r.Body, &s) != nil || s.ID == "" || strings.Contains(s.ID, "/") {
			return reply{400, []byte("Invalid file")}
		}
		if err := f.send(m, s.Tailnet, tailcfg.StableNodeID(s.ID), s.Device, s.File); err != nil {
			return reply{400, []byte(err.Error())}
		}
		return reply{200, []byte("{}")}
	case "POST files/cancel":
		var c struct{ ID int }
		if json.Unmarshal(r.Body, &c) != nil {
			return reply{400, []byte("Invalid transfer")}
		}
		f.drop(c.ID)
		return reply{200, []byte("{}")}
	}
	return Dispatch(ctx, m, msg)
}

func jsonReply(v any) reply {
	b, err := json.Marshal(v)
	if err != nil {
		return reply{500, []byte(err.Error())}
	}
	return reply{200, b}
}

// online calls fn for each tailnet that is on and has started.
func online(m *mux.Mux, fn func(name string, lc *local.Client)) {
	for _, t := range m.Tailnets() {
		s := t.Status()
		if !s.Enabled || s.State != "Running" {
			continue // LocalClient would wait for it to start or stop
		}
		if lc := t.LocalClient(); lc != nil {
			fn(s.Name, lc)
		}
	}
}

// waiting lists received files that nothing here has dealt with: not those
// being collected, nor those that failed or were cancelled, until that
// transfer is cleared. A tailnet whose policy has file sharing off has none.
func (f *Files) waiting(ctx context.Context, m *mux.Mux) []waitingFile {
	list := []waitingFile{}
	online(m, func(name string, lc *local.Client) {
		list = append(list, f.unhandled(name, func() ([]apitype.WaitingFile, error) { return lc.WaitingFiles(ctx) })...)
	})
	return list
}

// unhandled is what ask lists, less the files a transfer deals with. One that
// ends meanwhile has removed its file, which the answer may still have, so
// the transfers from before asking count too.
func (f *Files) unhandled(tailnet string, ask func() ([]apitype.WaitingFile, error)) []waitingFile {
	f.mu.Lock()
	since := f.lastID
	f.mu.Unlock()
	before := f.taken(tailnet, since)
	files, err := ask()
	if err != nil {
		return nil
	}
	after := f.taken(tailnet, since)
	var list []waitingFile
	for _, w := range files {
		if !before[w.Name] && !after[w.Name] {
			list = append(list, waitingFile{tailnet, w.Name, w.Size})
		}
	}
	return list
}

func targets(ctx context.Context, m *mux.Mux) []fileTarget {
	list := []fileTarget{}
	online(m, func(name string, lc *local.Client) {
		fts, err := lc.FileTargets(ctx)
		if err != nil {
			return
		}
		for _, t := range fts {
			host, _, _ := strings.Cut(t.Node.Name, ".")
			ft := fileTarget{Tailnet: name, ID: string(t.Node.StableID), Name: host, Online: t.Node.Online == nil || *t.Node.Online}
			if t.Node.Hostinfo.Valid() {
				ft.OS = t.Node.Hostinfo.OS()
			}
			list = append(list, ft)
		}
	})
	return list
}

// receive moves a waiting file to the inbox.
func (f *Files) receive(m *mux.Mux, w waitingFile) {
	f.start(&transfer{Tailnet: w.Tailnet, Name: w.Name, Incoming: true, Size: w.Size}, func(ctx context.Context, moved func(int64)) error {
		lc, err := client(m, w.Tailnet)
		if err != nil {
			return err
		}
		src, _, err := lc.GetWaitingFile(ctx, w.Name)
		if err != nil {
			return err
		}
		defer src.Close()
		dst, err := f.inbox.Create(partial)
		if err != nil {
			return err
		}
		_, err = io.Copy(dst, &counter{src, moved})
		if err = errors.Join(err, dst.Close()); err == nil {
			err = f.inbox.Rename(partial, f.free(w.Name))
		}
		if err != nil {
			return errors.Join(err, f.inbox.Remove(partial))
		}
		return lc.DeleteWaitingFile(ctx, w.Name)
	}, nil)
}

// free is name, or "name (2)" and so on when the inbox has one already.
func (f *Files) free(name string) string {
	ext := path.Ext(name)
	if ext == name {
		ext = "" // ".env" is all name
	}
	for i, try := 2, name; ; i++ {
		if _, err := f.inbox.Lstat(try); errors.Is(err, os.ErrNotExist) {
			return try
		}
		try = fmt.Sprintf("%s (%d)%s", strings.TrimSuffix(name, ext), i, ext)
	}
}

// send sends outbox/file, which is "<folder>/<name>", and removes its folder
// afterwards.
func (f *Files) send(m *mux.Mux, tailnet string, to tailcfg.StableNodeID, device, file string) error {
	folder, name, ok := strings.Cut(file, "/")
	if !ok || folder == "." || folder == ".." || !filepath.IsLocal(file) || strings.Contains(name, "/") {
		return errors.New("not a file in the outbox")
	}
	st, err := f.outbox.Stat(file)
	if err != nil || !st.Mode().IsRegular() {
		return errors.New("the file is gone")
	}
	f.start(&transfer{Tailnet: tailnet, Name: name, Device: device, Size: st.Size()}, func(ctx context.Context, moved func(int64)) error {
		lc, err := client(m, tailnet)
		if err != nil {
			return err
		}
		src, err := f.outbox.Open(file)
		if err != nil {
			return err
		}
		defer src.Close()
		return lc.PushFile(ctx, to, st.Size(), name, &counter{src, moved})
	}, func() { f.outbox.RemoveAll(folder) })
	return nil
}

func client(m *mux.Mux, tailnet string) (*local.Client, error) {
	t := m.Tailnet(tailnet)
	if t == nil {
		return nil, fmt.Errorf("%s was removed", tailnet)
	}
	if t.Enabled() { // or LocalClient would wait for it to stop
		if lc := t.LocalClient(); lc != nil {
			return lc, nil
		}
	}
	return nil, fmt.Errorf("%s is off", tailnet)
}

// start queues t and runs move when it's its turn. after runs at the end,
// however that went.
func (f *Files) start(t *transfer, move func(context.Context, func(int64)) error, after func()) {
	ctx, cancel := context.WithCancel(f.ctx)
	t.State, t.cancel = "waiting", cancel
	f.mu.Lock()
	f.lastID++
	t.ID = f.lastID
	f.list = append(f.list, t)
	f.mu.Unlock()

	set := func(change func()) {
		f.mu.Lock()
		defer f.mu.Unlock()
		change()
	}
	f.running.Go(func() {
		defer cancel()
		if after != nil {
			defer after()
		}
		select {
		case f.slot <- struct{}{}:
			defer func() { <-f.slot }()
		case <-ctx.Done():
			return
		}
		if ctx.Err() != nil {
			return // cancelled just as its turn came
		}
		set(func() {
			if t.State == "waiting" {
				t.State = "moving"
			}
		})
		err := move(ctx, func(n int64) { set(func() { t.Moved += n }) })
		set(func() {
			switch {
			case err == nil:
				t.State = "done"
			case t.State != "cancelled":
				t.State, t.Error = "failed", err.Error()
			}
		})
	})
}

func (f *Files) transfers() []transfer {
	f.mu.Lock()
	defer f.mu.Unlock()
	list := make([]transfer, 0, len(f.list))
	for _, t := range f.list {
		list = append(list, *t)
	}
	return list
}

// Busy reports whether a transfer is under way.
func (f *Files) Busy() bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.ContainsFunc(f.list, func(t *transfer) bool { return t.State == "waiting" || t.State == "moving" })
}

// taken is the names of a tailnet's incoming files whose transfer isn't
// done, or started after the one with the ID since.
func (f *Files) taken(tailnet string, since int) map[string]bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	names := map[string]bool{}
	for _, t := range f.list {
		if t.Incoming && t.Tailnet == tailnet && (t.State != "done" || t.ID > since) {
			names[t.Name] = true
		}
	}
	return names
}

// drop stops a transfer, or takes one that has ended off the list. A file
// that was being received stays listed as cancelled: it is still waiting in
// its tailnet and would be collected again otherwise.
func (f *Files) drop(id int) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.list = slices.DeleteFunc(f.list, func(t *transfer) bool {
		if t.ID != id {
			return false
		}
		if t.Incoming && (t.State == "waiting" || t.State == "moving") {
			t.State = "cancelled"
			t.cancel()
			return false
		}
		t.cancel()
		return true
	})
}

// counter reports the bytes read through it.
type counter struct {
	io.Reader
	moved func(int64)
}

func (c *counter) Read(p []byte) (int, error) {
	n, err := c.Reader.Read(p)
	c.moved(int64(n))
	return n, err
}
