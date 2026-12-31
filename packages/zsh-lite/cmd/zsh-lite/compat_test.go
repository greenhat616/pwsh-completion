package main

import (
	"strings"
	"testing"
)

func scoped(t *testing.T, src string) Rule {
	t.Helper()
	r, why := lower(src, "Unix/_demo", "demo", "")
	if why != "" {
		t.Fatal(why)
	}
	return r
}
func TestArrayAndEscapes(t *testing.T) {
	r := scoped(t, `#compdef demo
local -a opts
opts=(
  '(-q --quiet)'{-q,--quiet}'[quiet\: optional]'
)
opts+=( '--input=[input]:file\:name:_files -g "*.{txt,md}(-.)"' )
_arguments -s -S -A '-*' "$opts[@]" '1:name:_parameters'`)
	if len(r.Flags) != 3 || r.Flags[0].Tip != "quiet: optional" || r.Flags[2].Args[0].Kind != "file" || len(r.Flags[2].Args[0].Values) != 2 || r.Positions["1"].Kind != "environment" {
		t.Fatalf("%+v", r)
	}
}
func TestStateDescribe(t *testing.T) {
	r := scoped(t, `#compdef demo
local state
ops=( 'stop:stop process' 'start:start process' )
_arguments -C ':action:->op' '*::args:->opts'
case "$state" in
  op)
    _describe 'action' ops
  ;;
  opts)
    case $words[1] in
      start)
        _arguments '--dir=[folder]:folder:_directories'
      ;;
      stop)
        _arguments '--pid=[process]:process:_pids'
      ;;
    esac
  ;;
esac`)
	if len(r.Positions["1"].Values) != 2 || len(r.Children) != 2 {
		t.Fatalf("%+v", r)
	}
	if r.Children["stop"].Flags[0].Args[0].Kind != "pids" || r.Children["start"].Flags[0].Name != "--dir" {
		t.Fatal(r.Children)
	}
}
func TestUnknownBranch(t *testing.T) {
	for _, s := range []string{
		"if foo; then\n_arguments '--bad[no]'\nfi",
		"case $OSTYPE in\n*)\n_arguments '--bad[no]'\n;;\nesac",
		"_other() {\n  _arguments '--bad[no]'\n}\n_other",
		"local state\n_arguments '1:input:->unknown'",
		"local args\nargs=( $(run something) )\n_arguments $args",
	} {
		if r, why := lower(s, "test", "demo", ""); why == "" {
			t.Fatalf("unexpected rule from %s: %+v", s, r)
		}
	}
}
func TestServiceAndProviderIsolation(t *testing.T) {
	r := scoped(t, `#compdef demo other
local state
case "$service" in
  dem*)
    _arguments '--name[select]:cmd:_command_names' '*:path:_files'
  ;;
  other)
    _arguments '--leak[other]'
  ;;
esac`)
	if len(r.Flags) != 1 || r.Flags[0].Name != "--name" || r.Flags[0].Args[0].Kind != "commands" {
		t.Fatal(r)
	}
}
func TestActionForms(t *testing.T) {
	for input, want := range map[string]string{
		"_sequence -s , _hosts":                                  "hosts",
		"_values -s , 'modes' 'a[one]' 'b[two]'":                 "enum",
		"_alternative 'file:input:_files' 'user:account:_users'": "alternative",
		"_files -/":                   "directory",
		"_files -g '*.(foo|bar)(-.)'": "file",
		"->children":                  "hook",
		"_process_names":              "processes",
	} {
		a, ok := actionSpec(input, 0)
		if !ok || a.Kind != want {
			t.Fatalf("%s: %+v", input, a)
		}
	}
}
func TestPartialExtraction(t *testing.T) {
	r := scoped(t, "#compdef demo\nlocal data\n_arguments -- '--ok[ok]' $(printf '--unsafe[bad]') '--test[arg]:word:->result'")
	if len(r.Flags) != 2 || r.Flags[0].Name != "--ok" || r.Flags[1].Args[0].Provider != "result" {
		t.Fatalf("%+v", r)
	}
	if v := strings.Join(commandNames("#compdef -P python[0-9.]#"), ","); v != "python" {
		t.Fatal(v)
	}
}
