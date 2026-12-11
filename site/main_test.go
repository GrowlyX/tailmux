package main

import (
	"bytes"
	"image/png"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Exercise the real Markdown, template links and image paths under the
// GitHub Pages prefix. A root-only preview would miss broken subpath links.
func TestPages(t *testing.T) {
	s := site{repo: "..", out: t.TempDir(), siteURL: "https://example.org/tailmux/", basePath: "/tailmux/"}
	if err := s.build(); err != nil {
		t.Fatal(err)
	}
	read := func(name string) []byte {
		t.Helper()
		data, err := os.ReadFile(filepath.Join(s.out, name))
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	card, err := png.DecodeConfig(bytes.NewReader(read("og.png")))
	if err != nil || card.Width != 1200 || card.Height != 630 {
		t.Fatalf("invalid social card: %v, %v", card, err)
	}
	for _, view := range []string{"overview", "tailnets", "devices", "exit-node"} {
		for _, theme := range []string{"light", "dark"} {
			read("desktop/screenshots/" + view + "-" + theme + ".png")
		}
	}
	err = filepath.WalkDir(s.out, func(file string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || filepath.Ext(file) != ".html" {
			return nil
		}
		data, err := os.ReadFile(file)
		if err != nil {
			return err
		}
		for _, link := range attr.FindAllSubmatch(data, -1) {
			url := string(link[2])
			path, fragment, _ := strings.Cut(url, "#")
			if !strings.HasPrefix(path, "/") && path != "" {
				continue
			}
			target := file
			if path != "" {
				if !strings.HasPrefix(path, s.basePath) {
					t.Errorf("%s: missing site prefix on %s", file, url)
					continue
				}
				target = filepath.Join(s.out, strings.TrimPrefix(path, s.basePath))
				if strings.HasSuffix(path, "/") {
					target = filepath.Join(target, "index.html")
				}
			}
			if _, err := os.Stat(target); err != nil {
				t.Errorf("%s: %s: %v", file, url, err)
			} else if fragment != "" {
				html, err := os.ReadFile(target)
				if err != nil {
					return err
				}
				if !bytes.Contains(html, []byte(`id="`+fragment+`"`)) {
					t.Errorf("%s: broken fragment %s", file, url)
				}
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}
