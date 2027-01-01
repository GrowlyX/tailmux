package phone

import (
	"os"
	"regexp"
	"sync"
)

// LogLimit bounds each of the two log files.
const LogLimit = 256 << 10

// Log is the phone's diagnostics log: a file in the app group, so the app
// can show what the tunnel did even after iOS killed it. The file is
// shared and can be exported, so secrets are taken out before anything is
// written. When the file is full it becomes path+".1", replacing the one
// before.
type Log struct {
	mu   sync.Mutex
	path string
	max  int64
	f    *os.File
}

func OpenLog(path string) (*Log, error) { return openLog(path, LogLimit) }

func openLog(path string, limit int64) (*Log, error) {
	l := &Log{path: path, max: limit}
	return l, l.open()
}

func (l *Log) open() (err error) {
	// Append, so clearing the file from the app while this is open works.
	l.f, err = os.OpenFile(l.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	return err
}

// Write takes one log entry, as log.Logger sends them. It always reports
// success: there is nowhere to report a failed log write.
func (l *Log) Write(p []byte) (int, error) {
	b := redact(p)
	if int64(len(b)) > l.max {
		b = append(b[:l.max-1:l.max-1], '\n')
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.f == nil {
		return len(p), nil
	}
	if st, err := l.f.Stat(); err == nil && st.Size()+int64(len(b)) > l.max {
		l.f.Close()
		l.f = nil
		if os.Rename(l.path, l.path+".1") != nil {
			os.Remove(l.path)
		}
		if l.open() != nil {
			l.f = nil
			return len(p), nil
		}
	}
	l.f.Write(b)
	return len(p), nil
}

func (l *Log) Close() {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.f != nil {
		l.f.Close()
		l.f = nil
	}
}

var secrets = []struct {
	re   *regexp.Regexp
	with string
}{
	// Whatever follows a server's name in a URL: login links are secrets,
	// and control servers are free to pick where they put the secret.
	{regexp.MustCompile(`(?i)([a-z][a-z0-9+.-]*:\\?/\\?/)(?:[^\s/\\?#"'<>@]*@)?([^\s/\\?#"'<>]+)[/\\?#][^\s"'<>]*`), "$1$2/[redacted]"},
	// The same without a scheme.
	{regexp.MustCompile(`(?i)\b((?:[a-z0-9-]+\.)+[a-z][a-z0-9-]*(?::\d+)?)/[^\s"'<>]+`), "$1/[redacted]"},
	// Tailscale and Headscale keys, and key material in general.
	{regexp.MustCompile(`(?i)\b(tskey|hskey)-[^\s"'<>,;)]+`), "$1-[redacted]"},
	{regexp.MustCompile(`(?i)\b([a-z]*priv(?:ate)?(?:key)?):[0-9a-f]{16,}`), "$1:[redacted]"},
	{regexp.MustCompile(`(?i)\b(auth_?key|authorization|bearer|token|password|secret)(["']?\s*[:= ]\s*["']?)(?:bearer\s+)?[^\s"',;)]{8,}`), "$1$2[redacted]"},
}

func redact(p []byte) []byte {
	b := append([]byte(nil), p...)
	for _, s := range secrets {
		b = s.re.ReplaceAll(b, []byte(s.with))
	}
	return b
}
