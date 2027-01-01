package phone

import (
	"encoding/json"
	"errors"
	"reflect"
	"slices"
	"strconv"
	"strings"

	"github.com/tailscale/hujson"
)

// PolicyEdit is what EditPolicy answers.
type PolicyEdit struct {
	// Text is the file after the edit, with its comments and layout.
	Text string `json:"text,omitempty"`
	// JSON is the same file without comments, for programs.
	JSON json.RawMessage `json:"json,omitempty"`
	// Notes are the comments right above an entry, by its JSON Pointer.
	Notes map[string]string `json:"notes,omitempty"`
	Error string            `json:"error,omitempty"`
}

// policyOp is one of JSON Patch's add, replace and remove (RFC 6902), where
// add doesn't overwrite a name, or
// "rename", which gives a member the name in Value, or "note", which changes
// only the comment above an entry.
type policyOp struct {
	Op    string          `json:"op"`
	Path  string          `json:"path"`
	Value json.RawMessage `json:"value"`
	// Note becomes the comment above the entry. Empty removes it.
	Note *string `json:"note"`
}

// EditPolicy applies a list of policyOp to a policy file. What they don't
// touch keeps its comments and its layout. Without any it only reads the file.
func EditPolicy(text, patch string) PolicyEdit {
	e, err := editPolicy(text, patch)
	if err != nil {
		return PolicyEdit{Error: err.Error()}
	}
	return e
}

func editPolicy(text, patch string) (e PolicyEdit, err error) {
	if strings.TrimSpace(text) == "" {
		text = "{\n}\n"
	}
	v, err := hujson.Parse([]byte(text))
	if err != nil && !strings.HasSuffix(text, "\n") {
		v, err = hujson.Parse([]byte(text + "\n")) // a last comment needs one
	}
	if err != nil {
		return e, err
	}
	var ops []policyOp
	if patch != "" {
		if err := json.Unmarshal([]byte(patch), &ops); err != nil {
			return e, err
		}
	}
	bare := v.Clone() // the same file without comments, see below
	bare.Minimize()
	for _, op := range ops {
		if err := op.apply(&v); err != nil {
			return e, err
		}
		if err := op.apply(&bare); err != nil {
			return e, err
		}
	}
	e.Text = string(v.Pack())
	if v, err = hujson.Parse([]byte(e.Text)); err != nil {
		return e, err
	}
	e.Notes = map[string]string{}
	collectNotes(&v, "", 3, e.Notes)
	if e.JSON, err = hujson.Standardize([]byte(e.Text)); err != nil {
		return e, err
	}
	// Moving comments around must not turn a rule into one.
	var got, want any
	bare.Standardize()
	if json.Unmarshal(e.JSON, &got) != nil || json.Unmarshal(bare.Pack(), &want) != nil || !reflect.DeepEqual(got, want) {
		return PolicyEdit{}, errors.New("this edit would change other parts of the file, use the JSON editor")
	}
	return e, nil
}

func (op policyOp) apply(v *hujson.Value) error {
	cut := strings.LastIndexByte(op.Path, '/')
	if cut < 0 {
		return errors.New("an edit needs a path")
	}
	parent, name := op.Path[:cut], op.Path[cut+1:]
	switch op.Op {
	case "note":
	case "rename":
		i := index(v, parent, name)
		obj, ok := find(v, parent).(*hujson.Object)
		var to string
		if err := json.Unmarshal(op.Value, &to); err != nil || i < 0 || !ok {
			return errors.New("nothing to rename at " + op.Path)
		}
		if index(v, parent, escape(to)) >= 0 {
			return errors.New(to + " exists already")
		}
		obj.Members[i].Name.Value = hujson.String(to)
		name = escape(to)
	default:
		if op.Op == "replace" && editList(v, op.Path, op.Value) {
			break
		}
		if err := op.patch(v, parent, name); err != nil {
			return err
		}
	}
	if op.Note == nil {
		return nil
	}
	if name == "-" {
		name = strconv.Itoa(count(v, parent) - 1)
	}
	i := index(v, parent, name)
	if i < 0 {
		return errors.New("nothing at " + op.Path)
	}
	if e := above(v, parent, i); *op.Note != "" && !strings.Contains(string(*e), "\n") {
		breakUp(v.Find(parent), lineIndent(v, parent))
	}
	setNote(above(v, parent, i), *op.Note, op.Op != "add")
	return nil
}

func (op policyOp) patch(v *hujson.Value, parent, name string) error {
	where, err := json.Marshal(op.Path)
	if err != nil {
		return err
	}
	verb, err := json.Marshal(op.Op)
	if err != nil {
		return err
	}
	raw := `[{"op":` + string(verb) + `,"path":` + string(where)
	if op.Value != nil {
		value, err := hujson.Parse(op.Value)
		if err != nil {
			return err
		}
		value.Minimize()
		spaceOut(&value)
		raw += `,"value":` + string(value.Pack())
	}
	// Patch drops a list's trailing comma and puts new entries on the line of
	// the one before.
	before, comma := count(v, parent), trailingComma(v, parent)
	at := index(v, parent, name)
	if op.Op == "remove" && at >= 0 {
		remove(v, parent, at)
	} else if _, named := find(v, parent).(*hujson.Object); named && op.Op == "add" && at >= 0 {
		return errors.New(name + " exists already")
	} else if err := v.Patch([]byte(raw + "}]")); err != nil {
		return err
	}
	if count(v, parent) > before {
		comma = layOut(v, parent, name) || comma
	}
	if comma {
		addTrailingComma(v, parent)
	}
	return nil
}

// editList turns a list of texts into another one by taking out and adding
// entries, so that the others keep their comments. It answers false, and
// leaves the list alone, when that isn't enough.
func editList(v *hujson.Value, path string, value json.RawMessage) bool {
	old, ok := texts(v.Find(path))
	var want []string
	if !ok || json.Unmarshal(value, &want) != nil || len(want) == 0 {
		return false
	}
	var left []string
	for _, s := range old {
		if slices.Contains(want, s) {
			left = append(left, s)
		}
	}
	if len(left) == 0 || len(left) > len(want) || !slices.Equal(left, want[:len(left)]) {
		return false
	}
	for i := len(old) - 1; i >= 0; i-- {
		if !slices.Contains(want, old[i]) {
			comma := trailingComma(v, path)
			remove(v, path, i)
			if comma {
				addTrailingComma(v, path)
			}
		}
	}
	for _, s := range want[len(left):] {
		b, _ := json.Marshal(s)
		if (policyOp{Op: "add", Path: path + "/-", Value: b}).patch(v, path, "-") != nil {
			return false
		}
	}
	return true
}

func texts(v *hujson.Value) ([]string, bool) {
	if v == nil {
		return nil, false
	}
	c, ok := v.Value.(*hujson.Array)
	if !ok {
		return nil, false
	}
	var out []string
	for _, e := range c.Elements {
		l, ok := e.Value.(hujson.Literal)
		if !ok || l.Kind() != '"' {
			return nil, false
		}
		out = append(out, l.String())
	}
	return out, true
}

// spaceOut turns {"a":1,"b":[1,2]} into {"a": 1, "b": [1, 2]}.
func spaceOut(v *hujson.Value) {
	switch c := v.Value.(type) {
	case *hujson.Array:
		for i := range c.Elements {
			if i > 0 {
				c.Elements[i].BeforeExtra = hujson.Extra(" ")
			}
			spaceOut(&c.Elements[i])
		}
	case *hujson.Object:
		for i := range c.Members {
			m := &c.Members[i]
			if i > 0 {
				m.Name.BeforeExtra = hujson.Extra(" ")
			}
			m.Value.BeforeExtra = hujson.Extra(" ")
			spaceOut(&m.Value)
		}
	}
}

func escape(name string) string {
	return strings.NewReplacer("~", "~0", "/", "~1").Replace(name)
}

func find(v *hujson.Value, path string) hujson.ValueTrimmed {
	if p := v.Find(path); p != nil {
		return p.Value
	}
	return nil
}

func count(v *hujson.Value, path string) int {
	switch c := find(v, path).(type) {
	case *hujson.Array:
		return len(c.Elements)
	case *hujson.Object:
		return len(c.Members)
	}
	return 0
}

// index is the place of the entry with this name, as a JSON Pointer has it,
// in the list or object at path. It's -1 when there is none.
func index(v *hujson.Value, path, name string) int {
	switch c := find(v, path).(type) {
	case *hujson.Array:
		if i, err := strconv.Atoi(name); err == nil && i >= 0 && i < len(c.Elements) {
			return i
		}
	case *hujson.Object:
		for i, m := range c.Members {
			if escape(m.Name.Value.(hujson.Literal).String()) == name {
				return i
			}
		}
	}
	return -1
}

// above is what stands between an entry and the one before it.
func above(v *hujson.Value, path string, i int) *hujson.Extra {
	switch c := find(v, path).(type) {
	case *hujson.Array:
		return &c.Elements[i].BeforeExtra
	case *hujson.Object:
		return &c.Members[i].Name.BeforeExtra
	}
	return new(hujson.Extra)
}

// layOut puts the entry added to the list or object at path where the one
// before it is: on a new line with the same indent, or after a space. It
// answers whether the list should end with a comma.
func layOut(v *hujson.Value, path, name string) bool {
	var end hujson.Extra // before the closing bracket
	i := index(v, path, name)
	switch c := find(v, path).(type) {
	case *hujson.Array:
		end = c.AfterExtra
		if name == "-" {
			i = len(c.Elements) - 1
		}
	case *hujson.Object:
		end = c.AfterExtra
		c.Members[i].Value.BeforeExtra = hujson.Extra(" ")
	}
	e := above(v, path, i)
	outer, lines := indent(end)
	inner := outer + "  "
	if i > 0 {
		var ok bool
		if inner, ok = indent(*above(v, path, i-1)); !ok {
			if strings.TrimSpace(string(*e)) == "" {
				*e = hujson.Extra(" ")
			}
			return false
		}
	} else if !lines {
		return false
	}
	// Comments that already stand there belong to the line above.
	*e = hujson.Extra(strings.TrimRight(string(*e), " \t\n") + "\n" + inner)
	unit := "  "
	if rest, ok := strings.CutPrefix(inner, outer); ok && rest != "" {
		unit = rest
	}
	if obj, ok := find(v, path).(*hujson.Object); ok {
		spread(&obj.Members[i].Value, inner, unit)
	}
	return i == 0
}

// indent is what a line that ends in this extra starts with.
func indent(e hujson.Extra) (string, bool) {
	s := string(e)
	i := strings.LastIndexByte(s, '\n')
	if i < 0 {
		return "", false
	}
	line := s[i+1:]
	return line[:len(line)-len(strings.TrimLeft(line, " \t"))], true
}

// lineIndent is the indent of the line that the value at path starts on.
func lineIndent(v *hujson.Value, path string) string {
	for path != "" {
		cut := strings.LastIndexByte(path, '/')
		if i := index(v, path[:cut], path[cut+1:]); i >= 0 {
			if in, ok := indent(*above(v, path[:cut], i)); ok {
				return in
			}
		}
		path = path[:cut]
	}
	return ""
}

// breakUp gives each entry of a list or object a line of its own, so that
// there is room for a comment above it.
func breakUp(v *hujson.Value, at string) {
	own := func(e *hujson.Extra, in string) {
		s := string(*e)
		if strings.Contains(s, "\n") { // after a comment that needs its line
			*e = hujson.Extra(strings.TrimSuffix(strings.TrimRight(s, " \t"), "\n") + "\n" + in)
		} else if s = strings.TrimSpace(s); s != "" && in != at {
			*e = hujson.Extra("\n" + in + s + " ")
		} else if s != "" {
			*e = hujson.Extra(" " + s + "\n" + in)
		} else {
			*e = hujson.Extra("\n" + in)
		}
	}
	comma := func(e *hujson.Extra) {
		if *e == nil {
			*e = hujson.Extra{}
		}
	}
	switch c := v.Value.(type) {
	case *hujson.Object:
		for i := range c.Members {
			own(&c.Members[i].Name.BeforeExtra, at+"  ")
			comma(&c.Members[i].Value.AfterExtra)
		}
		own(&c.AfterExtra, at)
	case *hujson.Array:
		for i := range c.Elements {
			own(&c.Elements[i].BeforeExtra, at+"  ")
			comma(&c.Elements[i].AfterExtra)
		}
		own(&c.AfterExtra, at)
	}
}

// spread gives each entry of a new section a line of its own. The rules and
// the lists of names in it stay on one.
func spread(v *hujson.Value, at, unit string) {
	in := hujson.Extra("\n" + at + unit)
	switch c := v.Value.(type) {
	case *hujson.Object:
		for i := range c.Members {
			m := &c.Members[i]
			m.Name.BeforeExtra = in
			m.Value.AfterExtra = hujson.Extra{}
			spread(&m.Value, at+unit, unit)
		}
		if len(c.Members) > 0 {
			c.AfterExtra = hujson.Extra("\n" + at)
		}
	case *hujson.Array:
		if len(c.Elements) == 0 {
			return
		}
		if k := c.Elements[0].Value.Kind(); k != '{' && k != '[' {
			return
		}
		for i := range c.Elements {
			c.Elements[i].BeforeExtra = in
			c.Elements[i].AfterExtra = hujson.Extra{}
		}
		c.AfterExtra = hujson.Extra("\n" + at)
	}
}

// remove takes out an entry with the comment above it and the one after it.
// Patch leaves the closing bracket with the wrong indent.
func remove(v *hujson.Value, path string, i int) {
	e := *above(v, path, i)
	head, _, in := splitNote(e)
	var next *hujson.Extra
	comma := i < count(v, path)-1 || trailingComma(v, path)
	switch c := find(v, path).(type) {
	case *hujson.Array:
		c.Elements = append(c.Elements[:i], c.Elements[i+1:]...)
		next = &c.AfterExtra
	case *hujson.Object:
		c.Members = append(c.Members[:i], c.Members[i+1:]...)
		next = &c.AfterExtra
	}
	last := i == count(v, path)
	if !last {
		next = above(v, path, i)
	}
	// The comment after the entry goes too, however many lines it has.
	below := strings.Split(string(*next), "\n")
	inside, cut := inComment(below), 1
	for cut < len(below) && inside[cut] {
		cut++
	}
	rest := strings.Join(below[min(cut, len(below)):], "\n")
	if cut >= len(below) {
		if len(head) > 0 {
			*next = hujson.Extra(strings.Join(append(head, in), "\n"))
		} else if i == 0 {
			own := string(e)
			*next = hujson.Extra(own[:len(own)-len(strings.TrimLeft(own, " \t"))] + strings.TrimLeft(string(*next), " \t"))
		} else if last && !comma {
			*next = nil // it stood before the bracket, where a comma would be
		}
		return
	}
	if len(head) == 0 {
		head = []string{""}
	}
	line, after, more := strings.Cut(rest, "\n")
	if more && i == 0 && len(head) == 1 && strings.TrimSpace(line) == "" {
		rest = after
	}
	for n := len(head) - 1; n > 0 && strings.TrimSpace(head[n]) == "" && (last || more && strings.TrimSpace(line) == ""); n-- {
		head = head[:n]
	}
	*next = hujson.Extra(strings.Join(append(head, rest), "\n"))
}

func trailingComma(v *hujson.Value, path string) bool {
	e := lastExtra(v, path)
	return e != nil && *e != nil
}

func addTrailingComma(v *hujson.Value, path string) {
	if e := lastExtra(v, path); e != nil && *e == nil {
		*e = hujson.Extra{}
	}
}

// lastExtra is what stands between the last entry and its comma. It's nil
// when there is no comma.
func lastExtra(v *hujson.Value, path string) *hujson.Extra {
	switch c := find(v, path).(type) {
	case *hujson.Array:
		if n := len(c.Elements); n > 0 {
			return &c.Elements[n-1].AfterExtra
		}
	case *hujson.Object:
		if n := len(c.Members); n > 0 {
			return &c.Members[n-1].Value.AfterExtra
		}
	}
	return nil
}

// inComment tells for each line of an extra whether it starts inside a block
// comment.
func inComment(lines []string) []bool {
	out := make([]bool, len(lines)+1)
	for i, s := range lines {
		in := out[i]
		for s != "" {
			if in {
				_, rest, ok := strings.Cut(s, "*/")
				if !ok {
					break
				}
				s, in = rest, false
				continue
			}
			block, line := strings.Index(s, "/*"), strings.Index(s, "//")
			if block < 0 || line >= 0 && line < block {
				break
			}
			s, in = s[block+2:], true
		}
		out[i+1] = in
	}
	return out
}

// splitNote takes the lines above an entry apart: what belongs to others, the
// comment right above it, and its own line's indent.
func splitNote(e hujson.Extra) (head, note []string, indent string) {
	lines := strings.Split(string(e), "\n")
	if s := lines[len(lines)-1]; len(lines) > 1 && strings.TrimSpace(s) != "" { // a comment before it on its line
		lines = append(lines, s[:len(s)-len(strings.TrimLeft(s, " \t"))])
	}
	in := inComment(lines)
	last := len(lines) - 1
	from := last
	for i := last - 1; i > 0; i-- {
		if strings.TrimSpace(lines[i]) == "" && !in[i] {
			break
		}
		if !in[i] {
			from = i
		}
	}
	return lines[:from], lines[from:last], lines[last]
}

// setNote writes the comment above an entry, in place of the one that is there
// or after it.
func setNote(e *hujson.Extra, note string, replace bool) {
	head, old, in := splitNote(*e)
	if len(head) == 0 { // all on one line, and so without a comment
		return
	}
	if !replace {
		head = append(head, old...)
	}
	for line := range strings.SplitSeq(strings.TrimSpace(note), "\n") {
		if line = strings.TrimSpace(line); line != "" {
			head = append(head, in+"// "+line)
		}
	}
	*e = hujson.Extra(strings.Join(append(head, in), "\n"))
}

func collectNotes(v *hujson.Value, path string, depth int, to map[string]string) {
	add := func(name string, e hujson.Extra, value *hujson.Value) {
		p := path + "/" + name
		_, lines, _ := splitNote(e)
		for i, s := range lines {
			s = strings.TrimSpace(s)
			s = strings.TrimSuffix(strings.TrimPrefix(strings.TrimPrefix(s, "//"), "/*"), "*/")
			lines[i] = strings.TrimSpace(s)
		}
		if s := strings.TrimSpace(strings.Join(lines, "\n")); s != "" {
			to[p] = s
		}
		if depth > 1 {
			collectNotes(value, p, depth-1, to)
		}
	}
	switch c := v.Value.(type) {
	case *hujson.Array:
		for i := range c.Elements {
			add(strconv.Itoa(i), c.Elements[i].BeforeExtra, &c.Elements[i])
		}
	case *hujson.Object:
		for i := range c.Members {
			m := &c.Members[i]
			add(escape(m.Name.Value.(hujson.Literal).String()), m.Name.BeforeExtra, &m.Value)
		}
	}
}
