package zsh

import (
	"bufio"
	"fmt"
	"strings"
	"testing"
)

func TestCandidates(t *testing.T) {
	data := "ITEM\t--version\tprint\tversion\nITEM\t--verbose\tverb\nITEM\t--version\tdup\nITEM\t--help\tother\nITEM\t--v\x1b\tbad\nEND\n"
	got, err := collect(bufio.NewScanner(strings.NewReader(data)), "--v")
	if err != nil || len(got) != 2 || got[0].Value != "--verbose" || got[1].Value != "--version" || got[1].Description != "print version" {
		t.Fatal(got, err)
	}
}

func TestLimitKeepsStreamAligned(t *testing.T) {
	var data strings.Builder
	for i := 0; i < 1010; i++ {
		fmt.Fprintf(&data, "ITEM\t%d\n", i)
	}
	data.WriteString("END\nITEM\tnext\nEND\n")
	stream := bufio.NewScanner(strings.NewReader(data.String()))
	got, err := collect(stream, "")
	if err != nil || len(got) != 1000 {
		t.Fatal(len(got), err)
	}
	got, err = collect(stream, "")
	if err != nil || len(got) != 1 || got[0].Value != "next" {
		t.Fatal(got, err)
	}
}

func TestBrokenReply(t *testing.T) {
	for _, s := range []string{"ITEM\tx\n", "garbage\nEND\n"} {
		if _, err := collect(bufio.NewScanner(strings.NewReader(s)), ""); err == nil {
			t.Fatal("accepted incomplete response")
		}
	}
}
