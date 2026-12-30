package host

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

func TestInput(t *testing.T) {
	for _, s := range []string{"\r", "\n", "\t", "\x1b", ";", "foo bar", "$(id)", "*", "'", "|", "&", "\\", "foo\u009b", strings.Repeat("a", 2049)} {
		if _, err := toLine([]string{"test", s}); err == nil {
			t.Errorf("accepted invalid token %q", s)
		}
	}
	for _, args := range [][]string{nil, {"x"}, {"x", "", "a"}, {"-x", "a"}} {
		if _, err := toLine(args); err == nil {
			t.Errorf("accepted %q", args)
		}
	}
	if l, err := toLine([]string{"git", "switch", "中文/demo", ""}); err != nil || l != "git switch 中文/demo " {
		t.Fatal(l, err)
	}
}

func TestProtocol(t *testing.T) {
	req := strings.NewReader(`{"id":1,"args":["a","x;"]}
{"id":2,"args":["a","--v"]}
{"id":3,"args":["a",""]}
`)
	var calls []string
	var out bytes.Buffer
	err := Serve(req, &out, func(line, prefix string) ([]Candidate, error) {
		calls = append(calls, line+"|"+prefix)
		return []Candidate{{Value: "--version", Description: "version"}}, nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Join(calls, ",") != "a --v|--v,a |" {
		t.Fatal(calls)
	}
	decoder := json.NewDecoder(&out)
	for id := int64(1); id <= 3; id++ {
		var r reply
		if err := decoder.Decode(&r); err != nil {
			t.Fatal(err)
		}
		if r.ID != id || r.Version != "zsh-host/1" || (r.Error != "") != (id == 1) {
			t.Fatalf("unexpected reply: %+v", r)
		}
		if id != 1 && (len(r.Values) != 1 || r.Values[0].Value != "--version") {
			t.Fatal(r)
		}
	}
}

func TestBrokenStreams(t *testing.T) {
	backendErr := errors.New("backend closed")
	var out bytes.Buffer
	backend := func(string, string) ([]Candidate, error) { return nil, backendErr }
	if err := Serve(strings.NewReader("{"), &out, backend); err == nil {
		t.Fatal("accepted malformed JSON")
	}
	err := Serve(strings.NewReader(`{"id":4,"args":["a",""]}`), &out, backend)
	if !errors.Is(err, backendErr) || out.Len() != 0 {
		t.Fatal(err, out.String())
	}
}
