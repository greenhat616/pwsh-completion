//go:build windows && amd64

package main

import (
	"io"
	"strings"
	"testing"
)

func TestRejectInvalidRuntime(t *testing.T) {
	for _, args := range [][]string{nil, {"zsh.exe"}, {`C:\Windows\not-zsh.exe`}, {"one", "two"}} {
		if err := run(args, strings.NewReader(""), io.Discard); err == nil {
			t.Fatal(args)
		}
	}
}
