package phone

import (
	"reflect"
	"strings"
	"testing"
)

const policyFile = `// Who can reach what.
{
  "tagOwners": {"tag:ci": ["autogroup:admin"]},
  // Apps.
  "nodeAttrs": [
    {
      "target": ["*"], // everyone
      "app": {
        "tailscale.com/app-connectors": [
          {"name": "GitHub", "connectors": ["tag:ci"], "domains": ["github.com"]}, // ours
        ],
      },
    },
  ],
  "groups": {
    "group:a":  ["ann@example.com"], // aligned

    // The team.
    // All of it.
    "group:b":  ["bob@example.com"],
  },
}
`

func TestEditPolicy(t *testing.T) {
	const apps = `/nodeAttrs/0/app/tailscale.com~1app-connectors`
	for _, c := range []struct {
		name, patch string
		old, new    string // what the edit turns into what
	}{
		{"read", "", "", ""},
		{"add to a list", `[{"op":"add","path":"` + apps + `/-","value":{"name":"Jira","domains":["a.com","b.com"]}}]`,
			"// ours\n", "// ours\n          {\"name\": \"Jira\", \"domains\": [\"a.com\", \"b.com\"]},\n"},
		{"replace", `[{"op":"replace","path":"` + apps + `/0/domains","value":["x.com"]}]`, `["github.com"]`, `["x.com"]`},
		{"add to an object on one line", `[{"op":"add","path":"/tagOwners/tag:new","value":["autogroup:admin"]}]`,
			`"tag:ci": ["autogroup:admin"]`, `"tag:ci": ["autogroup:admin"], "tag:new": ["autogroup:admin"]`},
		{"add a section", `[{"op":"add","path":"/autoApprovers","value":{"routes":{"::/0":["tag:ci"]}}}]`,
			"  },\n}\n", "  },\n  \"autoApprovers\": {\n    \"routes\": {\n      \"::/0\": [\"tag:ci\"],\n    },\n  },\n}\n"},
		{"add a rule to a new section", `[{"op":"add","path":"/grants","value":[{"src":["*"],"dst":["*"],"ip":["*"]}]}]`,
			"  },\n}\n", "  },\n  \"grants\": [\n    {\"src\": [\"*\"], \"dst\": [\"*\"], \"ip\": [\"*\"]},\n  ],\n}\n"},
		{"remove with its comment", `[{"op":"remove","path":"/groups/group:b"}]`,
			"\n    // The team.\n    // All of it.\n    \"group:b\":  [\"bob@example.com\"],\n", ""},
		{"remove the first", `[{"op":"remove","path":"/groups/group:a"}]`,
			"    \"group:a\":  [\"ann@example.com\"], // aligned\n\n", ""},
		{"remove the only one on its line", `[{"op":"remove","path":"/tagOwners/tag:ci"}]`, `{"tag:ci": ["autogroup:admin"]}`, `{}`},
		{"remove a section", `[{"op":"remove","path":"/nodeAttrs"}]`, policyFile[strings.Index(policyFile, "  // Apps."):strings.Index(policyFile, "  \"groups\"")], ""},
		{"rename", `[{"op":"rename","path":"/groups/group:b","value":"group:team"}]`, `"group:b": `, `"group:team": `},
		{"change a note", `[{"op":"note","path":"/groups/group:b","note":"Just Bob."}]`, "// The team.\n    // All of it.", "// Just Bob."},
		{"remove a note", `[{"op":"note","path":"/groups/group:b","note":""}]`, "    // The team.\n    // All of it.\n", ""},
		{"add a note after a trailing comment", `[{"op":"add","path":"` + apps + `/-","value":{"name":"Jira"},"note":"New."}]`,
			"// ours\n", "// ours\n          // New.\n          {\"name\": \"Jira\"},\n"},
		{"add a note to an object on one line", `[{"op":"note","path":"/tagOwners/tag:ci","note":"CI."}]`,
			`{"tag:ci": ["autogroup:admin"]}`, "{\n    // CI.\n    \"tag:ci\": [\"autogroup:admin\"],\n  }"},
		{"add with a note to an object on one line", `[{"op":"add","path":"/tagOwners/tag:x","value":[],"note":"X."}]`,
			`{"tag:ci": ["autogroup:admin"]}`, "{\n    \"tag:ci\": [\"autogroup:admin\"],\n    // X.\n    \"tag:x\": [],\n  }"},
		{"no note on one line", `[{"op":"note","path":"/tagOwners/tag:ci","note":""}]`, "", ""},
	} {
		got := EditPolicy(policyFile, c.patch)
		want := policyFile
		if c.old != "" {
			want = strings.Replace(policyFile, c.old, c.new, 1)
		}
		if got.Error != "" || got.Text != want {
			t.Errorf("%s: %s\ngot:\n%s\nwant:\n%s", c.name, got.Error, got.Text, want)
		}
		if strings.Contains(string(got.JSON), "//") {
			t.Errorf("%s: comments in JSON:\n%s", c.name, got.JSON)
		}
	}
	for _, c := range [][2]string{
		{"{", ""}, {"{}", "["}, {"{}", `[{"op":"remove","path":"/a"}]`}, {"{}", `[{"op":"add","path":"/a/b","value":1}]`},
		{"{}", `[{"op":"note","path":"/a","note":"x"}]`}, {"{}", `[{"op":"rename","path":"/a","value":"b"}]`},
		{`{"a":1}`, `[{"op":"add","path":"/a","value":2}]`}, {`{"a":1,"b":2}`, `[{"op":"rename","path":"/a","value":"b"}]`}, {"{}", `[{"op":"add","path":"","value":1}]`},
	} {
		if got := EditPolicy(c[0], c[1]); got.Error == "" {
			t.Errorf("EditPolicy(%q, %q) = %q, want an error", c[0], c[1], got.Text)
		}
	}
}

// Comments in unusual places stay, and don't swallow what comes after them.
func TestEditPolicyOddLayouts(t *testing.T) {
	for _, c := range [][3]string{
		{"{\"a\": [{\"x\": 1}, // one\n  {\"x\": 2}]}", `{"op":"note","path":"/a/0","note":"N."}`,
			"{\"a\": [\n  // N.\n  {\"x\": 1}, // one\n  {\"x\": 2},\n]}"},
		{`{"a": {"b": 1 /* b */, "c": 2 /* end */ /* close */ }}`, `{"op":"note","path":"/a/b","note":"N."}`,
			"{\"a\": {\n  // N.\n  \"b\": 1 /* b */,\n  \"c\": 2, /* end */ /* close */\n}}"},
		{"{\"a\": [\n  /* old\n\n  // {\"x\": 0},\n  */\n  {\"x\": 1},\n  {\"x\": 2}, /* end */\n]}", `{"op":"remove","path":"/a/0"}`,
			"{\"a\": [\n  {\"x\": 2}, /* end */\n]}"},
		{"{\"a\": [\n  {\"x\": 1}, /* one\n  more */\n  {\"x\": 2}, /* two\n  more */\n  {\"x\": 3},\n]}", `{"op":"remove","path":"/a/1"}`,
			"{\"a\": [\n  {\"x\": 1}, /* one\n  more */\n  {\"x\": 3},\n]}"},
		{"{\"a\": [\n  /* one\n\n  // */ {\"x\": 1},\n]}", `{"op":"note","path":"/a/0","note":"N."}`, "{\"a\": [\n  // N.\n  {\"x\": 1},\n]}"},
		{"{\"a\": [\n  // First.\n  {\"x\": 1}, {\"x\": 2},\n]}", `{"op":"remove","path":"/a/0"}`, "{\"a\": [\n  {\"x\": 2},\n]}"},
		{"{\"a\": [\n  \"b\", // B\n  // C.\n  \"c\",\n  \"d\", // D\n]}", `{"op":"replace","path":"/a","value":["b","d","e"]}`,
			"{\"a\": [\n  \"b\", // B\n  \"d\", // D\n  \"e\",\n]}"},
		{`{"a": ["b", "c"]}`, `{"op":"replace","path":"/a","value":["c","b"]}`, `{"a": ["c", "b"]}`},
		{`{"a": ["b", "c" /* C */]}`, `{"op":"replace","path":"/a","value":["b"]}`, `{"a": ["b"]}`},
		{`{"a": ["b", /* C */ "c"]}`, `{"op":"replace","path":"/a","value":["c"]}`, `{"a": [/* C */ "c"]}`},
		{`{"a": ["b", "c"]}`, `{"op":"replace","path":"/a","value":[]}`, `{"a": []}`},
		{"{\r\n  \"a\": [\"b\"], // A\r\n}\r\n", `{"op":"add","path":"/c","value":1,"note":"C."}`,
			"{\r\n  \"a\": [\"b\"], // A\r\n  // C.\n  \"c\": 1,\n}\r\n"},
	} {
		if got := EditPolicy(c[0], "["+c[1]+"]"); got.Text != c[2] {
			t.Errorf("EditPolicy(%q, %s) =\n%q %s, want\n%q", c[0], c[1], got.Text, got.Error, c[2])
		}
	}
}

func TestEditEmptyPolicy(t *testing.T) {
	const first = `{"op":"add","path":"/groups","value":{"group:a":["ann@example.com"]}}`
	for _, c := range [][3]string{
		{"", first, "{\n  \"groups\": {\n    \"group:a\": [\"ann@example.com\"],\n  },\n}\n"},
		{"", first + `,{"op":"add","path":"/groups/group:b","value":["bob@example.com"]}`,
			"{\n  \"groups\": {\n    \"group:a\": [\"ann@example.com\"],\n    \"group:b\": [\"bob@example.com\"],\n  },\n}\n"},
		{"{}", first, `{"groups": {"group:a": ["ann@example.com"]}}`},
		{"{} // end", first, "{\"groups\": {\"group:a\": [\"ann@example.com\"]}} // end\n"},
		{"{\n\t\"grants\": [\n\t],\n}", `{"op":"add","path":"/grants/-","value":{"src":["*"]}}`, "{\n\t\"grants\": [\n\t  {\"src\": [\"*\"]},\n\t],\n}"},
	} {
		if got := EditPolicy(c[0], "["+c[1]+"]"); got.Text != c[2] {
			t.Errorf("EditPolicy(%q, %s) = %q %s, want %q", c[0], c[1], got.Text, got.Error, c[2])
		}
	}
}

func TestPolicyNotes(t *testing.T) {
	want := map[string]string{"/nodeAttrs": "Apps.", "/groups/group:b": "The team.\nAll of it."}
	if got := EditPolicy(policyFile, "").Notes; !reflect.DeepEqual(got, want) {
		t.Errorf("notes = %q, want %q", got, want)
	}
	// A note is found again after it was written, except on a shared line.
	got := EditPolicy(policyFile, `[{"op":"note","path":"/nodeAttrs/0","note":"Two\n\nlines"}]`)
	if got.Notes["/nodeAttrs/0"] != "Two\nlines" {
		t.Errorf("note = %q %s\n%s", got.Notes["/nodeAttrs/0"], got.Error, got.Text)
	}
}
