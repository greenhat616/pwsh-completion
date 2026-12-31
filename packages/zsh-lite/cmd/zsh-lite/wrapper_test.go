package main

import "testing"

func TestWrappedCommand(t *testing.T) {
	source := logical("#compdef example\n_example() {\n_arguments '1:mode:(list show)' '--dir=[root]:folder:_directories'\n}\n_example \"$@\"")
	r, reason := extract(source, "_example", "example", "")
	if reason != "" || len(r.Flags) != 1 || r.Flags[0].Args[0].Kind != "directory" || r.Positions["1"].Values[0] != "list" {
		t.Fatal(reason, r)
	}
}
func TestGlob(t *testing.T) {
	r, reason := extract([]string{"compadd -- *(N)"}, "_example", "example", "")
	if reason != "" || r.Positions["*"].Kind != "cwd" {
		t.Fatal(reason, r)
	}
}
