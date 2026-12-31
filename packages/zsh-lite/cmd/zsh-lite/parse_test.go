package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestExtract(t *testing.T) {
	lines := logical("#compdef example\n_arguments -s \\\n '(-a --all)'{-a,--all}'[all values]' \\\n '--format=[format]:style:(raw text)' '1:file:_files' '*:dir:_directories'")
	r, why := extract(lines, "_example", "example", "")
	if why != "" || len(r.Flags) != 3 || r.Flags[1].Name != "--all" || r.Flags[2].Args[0].Values[1] != "text" || r.Positions["1"].Kind != "file" || r.Positions["*"].Kind != "directory" {
		t.Fatal(why, r)
	}
}
func TestUnsafeOrDynamic(t *testing.T) {
	for _, src := range []string{
		"if foo; then\n_arguments '--x[foo]'\nfi",
		"_arguments $(echo '--x[foo]')",
		"_arguments `echo foo`",
		"compadd -- $(echo abc)",
		"_arguments '--x[foo]' ; _arguments '--other[foo]'",
		"case $variant in\ngnu)\n_arguments '--x[foo]'\n;;\nesac",
	} {
		if _, why := extract(logical(src), "_foo", "foo", ""); why == "" {
			t.Fatalf("accepted %q", src)
		}
	}
}
func TestArm(t *testing.T) {
	lines := logical("case $service in\nfoo)\n_arguments '--foo[value]:label [default]' \n;;\nbar)\n_arguments '--bar[runs]:action:->state'\n;;\nesac")
	r, why := extract(lines, "_foo", "foo", "")
	if why != "" || len(r.Flags) != 1 || r.Flags[0].Name != "--foo" || r.Flags[0].Tip != "value" || len(r.Flags[0].Args) != 1 {
		t.Fatal(why, r)
	}
	b, _ := extract(lines, "_foo", "bar", "")
	if b.Flags[0].Args[0].Kind != "hook" || b.Flags[0].Args[0].Provider != "state" || b.Skipped == 0 {
		t.Fatal(b)
	}
}
func TestDuplicate(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"_one", "_two"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("#compdef demo\n_arguments '--value[ok]'\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	out := t.TempDir()
	if err := compile(dir, out, ""); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(out, "rules.json"))
	if err != nil || !json.Valid(b) || strings.Contains(string(b), "demo") {
		t.Fatal(err, string(b))
	}
}
