// Command site builds tailmux's website from README.md and docs/*.md.
//
//	go run . -repo .. -out _site -version v1.9.5
//
// The output is plain static files for GitHub Pages: a landing page, one page
// per doc (plus its Markdown source next to it), sitemap.xml, robots.txt,
// llms.txt and 404.html.
package main

import (
	"bytes"
	"embed"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"html/template"
	"log"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"unicode"

	"github.com/yuin/goldmark"
	"github.com/yuin/goldmark/ast"
	"github.com/yuin/goldmark/extension"
	"github.com/yuin/goldmark/parser"
	"github.com/yuin/goldmark/renderer/html"
	"github.com/yuin/goldmark/text"
)

const (
	repoURL = "https://github.com/GrowlyX/tailmux"
	blobURL = repoURL + "/blob/main/"
	rawURL  = "https://raw.githubusercontent.com/GrowlyX/tailmux/main/"
)

//go:embed templates/*.html style.css assets/*
var files embed.FS

type site struct {
	repo, out string
	siteURL   string // https://growlyx.github.io/tailmux/
	basePath  string // /tailmux/
	version   string
	docs      []*doc
	tmpl      *template.Template
}

type doc struct {
	Slug        string // "tun"
	Source      string // "docs/tun.md"
	Title       string // first H1
	NavTitle    string // from the README's docs list, else Title
	Description string
	Summary     string // the README's one-line description, if any
	Body        template.HTML
	markdown    []byte
}

func main() {
	s := &site{}
	flag.StringVar(&s.repo, "repo", "..", "repository root")
	flag.StringVar(&s.out, "out", "_site", "output directory")
	flag.StringVar(&s.siteURL, "url", "https://growlyx.github.io/tailmux/", "site URL, with a trailing slash")
	flag.StringVar(&s.version, "version", "", "latest release tag, e.g. v1.9.5")
	flag.Parse()
	if !strings.HasSuffix(s.siteURL, "/") {
		s.siteURL += "/"
	}
	s.basePath = "/" + strings.TrimPrefix(strings.SplitN(strings.TrimPrefix(strings.TrimPrefix(s.siteURL, "https://"), "http://"), "/", 2)[1], "/")
	if err := s.build(); err != nil {
		log.Fatal(err)
	}
}

func (s *site) build() error {
	funcs := template.FuncMap{"jsonld": s.jsonLD}
	t, err := template.New("").Funcs(funcs).ParseFS(files, "templates/*.html")
	if err != nil {
		return err
	}
	s.tmpl = t
	if err := os.RemoveAll(s.out); err != nil {
		return err
	}
	if err := s.loadDocs(); err != nil {
		return err
	}
	for _, d := range s.docs {
		if err := s.page(path.Join("docs", d.Slug, "index.html"), "doc.html", pageData{
			Site: s, Doc: d,
			Title:       d.Title + " · tailmux docs",
			Description: d.Description,
			Path:        "docs/" + d.Slug + "/",
		}); err != nil {
			return err
		}
		if err := s.write(path.Join("docs", d.Slug+".md"), d.markdown); err != nil {
			return err
		}
	}
	if err := s.page("index.html", "home.html", pageData{
		Site:        s,
		Title:       "tailmux — All your Tailscale tailnets at once",
		Description: "tailmux connects one computer to multiple Tailscale tailnets at the same time. Free and open source (BSD-3) for macOS, Windows and Linux.",
		Path:        "",
	}); err != nil {
		return err
	}
	if err := s.page("404.html", "404.html", pageData{Site: s, Title: "Not found · tailmux", Path: "404.html", NoIndex: true}); err != nil {
		return err
	}
	css, _ := files.ReadFile("style.css")
	if err := s.write("style.css", css); err != nil {
		return err
	}
	if err := s.copyAssets(); err != nil {
		return err
	}
	if err := s.write(".nojekyll", nil); err != nil {
		return err
	}
	if err := s.write("robots.txt", []byte("User-agent: *\nAllow: /\n\nSitemap: "+s.siteURL+"sitemap.xml\n")); err != nil {
		return err
	}
	if err := s.sitemap(); err != nil {
		return err
	}
	return s.llms()
}

type pageData struct {
	Site        *site
	Doc         *doc
	Title       string
	Description string
	Path        string // relative to the site root, "" for the home page
	NoIndex     bool
}

func (p pageData) Canonical() string { return p.Site.siteURL + p.Path }
func (p pageData) Base() string      { return p.Site.basePath }

func (s *site) page(name, tmpl string, data pageData) error {
	var b bytes.Buffer
	if err := s.tmpl.ExecuteTemplate(&b, tmpl, data); err != nil {
		return fmt.Errorf("%s: %w", name, err)
	}
	return s.write(name, b.Bytes())
}

func (s *site) write(name string, b []byte) error {
	p := filepath.Join(s.out, filepath.FromSlash(name))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	return os.WriteFile(p, b, 0o644)
}

// jsonLD describes tailmux as a SoftwareApplication, with the page as its
// mainEntityOfPage.
func (s *site) jsonLD(p pageData) template.JS {
	v := map[string]any{
		"@context":            "https://schema.org",
		"@type":               "SoftwareApplication",
		"name":                "tailmux",
		"alternateName":       "GrowlyX/tailmux",
		"description":         "tailmux connects one computer to multiple Tailscale tailnets at the same time and sends each connection to the tailnet that owns it.",
		"applicationCategory": "NetworkingApplication",
		"operatingSystem":     "macOS, Windows, Linux",
		"url":                 s.siteURL,
		"downloadUrl":         repoURL + "/releases/latest",
		"installUrl":          s.siteURL + "docs/install/",
		"license":             "https://opensource.org/license/bsd-3-clause",
		"isAccessibleForFree": true,
		"sameAs":              []string{repoURL},
		"image":               s.siteURL + "og.png",
		"offers":              map[string]any{"@type": "Offer", "price": "0", "priceCurrency": "USD"},
		"mainEntityOfPage":    p.Canonical(),
	}
	if s.version != "" {
		v["softwareVersion"] = strings.TrimPrefix(s.version, "v")
	}
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return template.JS(b)
}

// loadDocs renders every docs/*.md, in the order the README's docs list uses.
func (s *site) loadDocs() error {
	order, nav, err := s.readmeDocs()
	if err != nil {
		return err
	}
	paths, err := filepath.Glob(filepath.Join(s.repo, "docs", "*.md"))
	if err != nil {
		return err
	}
	rank := func(slug string) int {
		for i, o := range order {
			if o == slug {
				return i
			}
		}
		return len(order)
	}
	for _, p := range paths {
		slug := strings.TrimSuffix(filepath.Base(p), ".md")
		src, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		d, err := s.render(slug, src)
		if err != nil {
			return fmt.Errorf("%s: %w", p, err)
		}
		d.NavTitle = d.Title
		if n, ok := nav[slug]; ok {
			d.NavTitle = n.title
			if n.desc != "" {
				d.Summary = n.desc
				d.Description = truncate(n.title+": "+n.desc+". "+d.Description, 160)
			}
		}
		s.docs = append(s.docs, d)
	}
	sort.SliceStable(s.docs, func(i, j int) bool {
		ri, rj := rank(s.docs[i].Slug), rank(s.docs[j].Slug)
		if ri != rj {
			return ri < rj
		}
		return s.docs[i].Slug < s.docs[j].Slug
	})
	if len(s.docs) == 0 {
		return errors.New("no docs found")
	}
	return nil
}

type navEntry struct{ title, desc string }

var docsItem = regexp.MustCompile(`^- \[([^\]]+)\]\(docs/([a-z0-9-]+)\.md\)(?::\s*(.*))?$`)

// readmeDocs reads the README's "## Docs" list: titles, order and one-line
// descriptions for the docs.
func (s *site) readmeDocs() ([]string, map[string]navEntry, error) {
	b, err := os.ReadFile(filepath.Join(s.repo, "README.md"))
	if err != nil {
		return nil, nil, err
	}
	var order []string
	nav := map[string]navEntry{}
	in := false
	for _, line := range strings.Split(string(b), "\n") {
		if strings.HasPrefix(line, "## ") {
			in = strings.TrimSpace(line) == "## Docs"
			continue
		}
		if !in {
			continue
		}
		if m := docsItem.FindStringSubmatch(strings.TrimSpace(line)); m != nil {
			order = append(order, m[2])
			nav[m[2]] = navEntry{title: m[1], desc: plain(m[3])}
		}
	}
	return order, nav, nil
}

var md = goldmark.New(
	goldmark.WithExtensions(extension.GFM),
	goldmark.WithParserOptions(parser.WithAutoHeadingID()),
	goldmark.WithRendererOptions(html.WithUnsafe()),
)

func (s *site) render(slug string, src []byte) (*doc, error) {
	ctx := parser.NewContext(parser.WithIDs(&githubIDs{seen: map[string]int{}}))
	root := md.Parser().Parse(text.NewReader(src), parser.WithContext(ctx))
	d := &doc{Slug: slug, Source: "docs/" + slug + ".md", markdown: src}
	var h1 ast.Node
	_ = ast.Walk(root, func(n ast.Node, entering bool) (ast.WalkStatus, error) {
		if !entering {
			return ast.WalkContinue, nil
		}
		switch n := n.(type) {
		case *ast.Heading:
			if n.Level == 1 && h1 == nil {
				h1 = n
				d.Title = plain(string(n.Text(src))) //nolint:staticcheck // plain text of the heading
				return ast.WalkSkipChildren, nil
			}
		case *ast.Paragraph:
			if d.Description == "" {
				if t := plain(string(n.Text(src))); len(t) > 40 { //nolint:staticcheck
					d.Description = truncate(t, 160)
				}
			}
		}
		return ast.WalkContinue, nil
	})
	if h1 != nil {
		h1.Parent().RemoveChild(h1.Parent(), h1)
	}
	if d.Title == "" {
		d.Title = slug
	}
	var b bytes.Buffer
	if err := md.Renderer().Render(&b, src, root); err != nil {
		return nil, err
	}
	d.Body = template.HTML(s.rewrite(b.String()))
	return d, nil
}

var attr = regexp.MustCompile(`(href|src|srcset)="([^"]*)"`)

// rewrite points the links in a doc at the site: other docs become their
// pages, images in docs/ are copied next to them, and anything else in the
// repository goes to GitHub.
func (s *site) rewrite(h string) string {
	return attr.ReplaceAllStringFunc(h, func(m string) string {
		sub := attr.FindStringSubmatch(m)
		name, target := sub[1], sub[2]
		if target == "" || strings.HasPrefix(target, "#") || strings.Contains(target, "://") || strings.HasPrefix(target, "mailto:") {
			return m
		}
		file, frag, _ := strings.Cut(target, "#")
		if frag != "" {
			frag = "#" + frag
		}
		p := path.Clean(path.Join("docs", file))
		switch {
		case strings.HasPrefix(p, "docs/") && strings.HasSuffix(p, ".md") && !strings.Contains(strings.TrimPrefix(p, "docs/"), "/"):
			if _, err := os.Stat(filepath.Join(s.repo, filepath.FromSlash(p))); err == nil {
				return fmt.Sprintf(`%s="%sdocs/%s/%s"`, name, s.basePath, strings.TrimSuffix(path.Base(p), ".md"), frag)
			}
		case (name == "src" || name == "srcset") && (strings.HasPrefix(p, "docs/") || strings.HasPrefix(p, "desktop/screenshots/")):
			return fmt.Sprintf(`%s="%s%s"`, name, s.basePath, p)
		case name == "src" || name == "srcset":
			return fmt.Sprintf(`%s="%s%s"`, name, rawURL, p)
		}
		return fmt.Sprintf(`%s="%s%s%s"`, name, blobURL, p, frag)
	})
}

// Use the same app captures in the docs and the product tour. The social
// card is pre-rendered so Pages needs neither a browser nor a font package.
func (s *site) copyAssets() error {
	assets, err := files.ReadDir("assets")
	if err != nil {
		return err
	}
	for _, entry := range assets {
		name := "assets/" + entry.Name()
		b, err := files.ReadFile(name)
		if err != nil {
			return err
		}
		if err := s.write(name, b); err != nil {
			return err
		}
	}
	for _, dir := range []string{"docs", "desktop/screenshots"} {
		entries, err := os.ReadDir(filepath.Join(s.repo, dir))
		if err != nil {
			return err
		}
		for _, e := range entries {
			if e.IsDir() || filepath.Ext(e.Name()) == ".md" {
				continue
			}
			name := path.Join(dir, e.Name())
			b, err := os.ReadFile(filepath.Join(s.repo, filepath.FromSlash(name)))
			if err != nil {
				return err
			}
			if err := s.write(name, b); err != nil {
				return err
			}
		}
	}
	card, err := os.ReadFile(filepath.Join(s.repo, "docs", "banner-light.png"))
	if err != nil {
		return err
	}
	return s.write("og.png", card)
}

func (s *site) sitemap() error {
	var b strings.Builder
	b.WriteString(`<?xml version="1.0" encoding="UTF-8"?>` + "\n" + `<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">` + "\n")
	b.WriteString("  <url><loc>" + s.siteURL + "</loc></url>\n")
	for _, d := range s.docs {
		b.WriteString("  <url><loc>" + s.siteURL + "docs/" + d.Slug + "/</loc></url>\n")
	}
	b.WriteString("</urlset>\n")
	return s.write("sitemap.xml", []byte(b.String()))
}

// llms.txt for the site, per https://llmstxt.org: a summary, then each doc
// with a link to its Markdown source.
func (s *site) llms() error {
	var b strings.Builder
	b.WriteString("# tailmux (GrowlyX/tailmux)\n\n")
	b.WriteString("> tailmux connects one computer to multiple Tailscale tailnets at the same time. Tailscale's client joins one tailnet at a time; tailmux joins them all and sends each connection to the tailnet that owns it. Free and open source (BSD-3-Clause), written in Go, for macOS, Windows and Linux. Source: " + repoURL + "\n\n")
	b.WriteString("tailmux is an independent open-source project, not made by Tailscale Inc. Install with `brew install growlyx/tap/tailmux`, or from " + repoURL + "/releases/latest")
	if s.version != "" {
		b.WriteString(" (latest: " + s.version + ")")
	}
	b.WriteString(".\n\n## Docs\n\n")
	for _, d := range s.docs {
		line := "- [" + d.NavTitle + "](" + s.siteURL + "docs/" + d.Slug + ".md)"
		if d.Summary != "" {
			line += ": " + d.Summary
		} else if d.Description != "" {
			line += ": " + d.Description
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n## Optional\n\n- [Source code](" + repoURL + ")\n- [Releases](" + repoURL + "/releases)\n")
	return s.write("llms.txt", []byte(b.String()))
}

// githubIDs generates heading IDs the way GitHub does, so links like
// tun.md#why-does-a-name-resolve-to-19818xx keep working.
type githubIDs struct{ seen map[string]int }

func (g *githubIDs) Generate(value []byte, _ ast.NodeKind) []byte {
	var b strings.Builder
	for _, r := range strings.ToLower(string(value)) {
		switch {
		case unicode.IsLetter(r) || unicode.IsDigit(r) || r == '-' || r == '_':
			b.WriteRune(r)
		case r == ' ':
			b.WriteByte('-')
		}
	}
	id := b.String()
	if n := g.seen[id]; n > 0 {
		g.seen[id] = n + 1
		id = fmt.Sprintf("%s-%d", id, n)
	} else {
		g.seen[id] = 1
	}
	return []byte(id)
}

func (g *githubIDs) Put(value []byte) { g.seen[string(value)]++ }

var (
	mdLink = regexp.MustCompile(`\[([^\]]*)\]\([^)]*\)`)
	spaces = regexp.MustCompile(`\s+`)
)

// plain strips Markdown links and code marks from a line of text.
func plain(s string) string {
	s = mdLink.ReplaceAllString(s, "$1")
	s = strings.NewReplacer("`", "", "**", "").Replace(s)
	return strings.TrimSpace(spaces.ReplaceAllString(s, " "))
}

func truncate(s string, n int) string {
	if strings.HasSuffix(s, ":") {
		s = strings.TrimSuffix(s, ":") + "."
	}
	if len(s) <= n {
		return s
	}
	cut := strings.LastIndex(s[:n-1], " ")
	if cut < 0 {
		cut = n - 1
	}
	return strings.TrimRight(s[:cut], ",;:") + "…"
}

// SiteURL and Docs are for the templates.
func (s *site) SiteURL() string { return s.siteURL }
func (s *site) Docs() []*doc    { return s.docs }
func (s *site) Version() string { return s.version }
