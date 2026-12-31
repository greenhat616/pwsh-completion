package engine

import (
	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/host"
	"testing"
)

func TestPSCDataOnly(t *testing.T) {
	dir := t.TempDir()
	write(t, dir, "psc-foo.json", `{
 "next":[{"name":"run","alias":["start"],"tip":["{{ unsafe }}","Run it"],"option":[{"name":"--force","alias":["-f"]} ]},{"name":"$(bad)"}],
 "global_option":[{"name":"--help"}]
 }`)
	e := New(dir, nil)
	for _, tc := range []struct {
		args []string
		want string
	}{
		{[]string{"foo", "r"}, "run"},
		{[]string{"foo", "st"}, "start"},
		{[]string{"foo", "run", "--h"}, "--help"},
		{[]string{"foo", "run", "-f"}, "-f"},
		{[]string{"foo", "run", "--fo"}, "--force"},
	} {
		r, _ := e.Complete(host.Request{Provider: "index", Bridge: "psc", Args: tc.args})
		if r.Source != "psc-index" || len(r.Values) != 1 || r.Values[0].Value != tc.want {
			t.Fatal(tc, r)
		}
		if tc.want == "run" && r.Values[0].Description != "Run it" {
			t.Fatal(r)
		}
	}
	r, _ := e.Complete(host.Request{Provider: "index", Bridge: "psc", Args: []string{"foo", "$("}})
	if r.Source != "miss" {
		t.Fatal(r)
	}
}
