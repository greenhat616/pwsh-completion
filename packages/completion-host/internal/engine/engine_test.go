package engine

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/host"
)

func write(t *testing.T, dir, name, data string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestIndexOrderAndInvalidation(t *testing.T) {
	dir := t.TempDir()
	write(t, dir, "static.json", `{"git ":{"status":"show","show":"view","stage":"add","stash":"save"},"rg --color ":{"auto":"a","always":"b"},"git log --":{"--oneline":"test"}}`)
	e := New(dir, nil)
	q := host.Request{Provider: "index", Args: []string{"git", "sta"}}
	a, _ := e.Complete(q)
	if a.Source != "static" || a.Groups != 3 || len(a.Values) != 3 || a.Values[0].Value != "status" || a.Values[1].Value != "stage" || a.Values[2].Value != "stash" {
		t.Fatal(a)
	}
	q.CWD = `D:\other`
	q.Args = []string{"rg", "--color=au"}
	b, _ := e.Complete(q)
	if b.Generation != a.Generation || len(b.Values) != 1 || b.Values[0].Value != "--color=auto" {
		t.Fatal(b)
	}
	q.Args = []string{"git", "log", "--o"}
	if r, _ := e.Complete(q); len(r.Values) != 1 || r.Values[0].Value != "--oneline" {
		t.Fatal(r)
	}
	q.Args = []string{"git log", "--o"}
	if r, _ := e.Complete(q); r.Source != "miss" {
		t.Fatal("argument collision", r)
	}
	q.Args = []string{"git", "sta"}
	write(t, dir, "static.json", `{"git ":{"start":"new"}}`)
	if r, _ := e.Complete(q); r.Generation == a.Generation || len(r.Values) != 1 || r.Values[0].Value != "start" {
		t.Fatal(r)
	}
	write(t, dir, "static.json", `{`)
	if r, _ := e.Complete(q); r.Source != "miss" {
		t.Fatal(r)
	}
}

func TestProviderIsolation(t *testing.T) {
	dir := t.TempDir()
	e := New(dir, nil)
	q := host.Request{Provider: "index", Args: []string{"tool", "--v"}, Bridge: "zsh", Stamp: 639266031510000000, Length: 500}
	write(t, dir, "zsh-tool.json", `{"name":"tool","stamp":639266031510000000,"length":500,"groups":{"tool --":{"--version":"ok"}}}`)
	if r, _ := e.Complete(q); r.Source != "zsh-index" || len(r.Values) != 1 {
		t.Fatal(r)
	}
	q.Bridge = "cobra"
	if r, _ := e.Complete(q); r.Source != "miss" {
		t.Fatal(r)
	}
	q.Bridge = "zsh"
	q.Stamp++
	if r, _ := e.Complete(q); r.Source != "miss" {
		t.Fatal("old executable", r)
	}
}

func TestCacheKeyExpiryAndBypass(t *testing.T) {
	now := time.Now()
	calls := 0
	e := New("", func(q host.Request) (host.Result, error) {
		calls++
		return host.Result{Values: []host.Candidate{{Value: "yes"}}, ZLEMicros: 71}, nil
	})
	e.now = func() time.Time { return now }
	q := host.Request{Args: []string{"git", "a b", ""}, CWD: `C:\x`}
	first, _ := e.Complete(q)
	q.ID++
	hit, _ := e.Complete(q)
	if first.Cached || !hit.Cached || hit.ZLEMicros != 0 || calls != 1 {
		t.Fatal(first, hit, calls)
	}
	q.Live = true
	if r, _ := e.Complete(q); r.Cached {
		t.Fatal("bypass")
	}
	q.Live = false
	now = now.Add(ttl)
	if r, _ := e.Complete(q); r.Cached {
		t.Fatal("expired")
	}
	q.CWD = `D:\y`
	e.Complete(q)
	q.Args = []string{"git", "a", "b", ""}
	e.Complete(q)
	q.Provider = "carapace"
	e.Complete(q)
	q.Bridge = "cobra"
	e.Complete(q)
	if calls != 7 {
		t.Fatal(calls)
	}
}

func TestConcurrentMiss(t *testing.T) {
	var calls atomic.Int32
	started, release := make(chan struct{}), make(chan struct{})
	e := New("", func(q host.Request) (host.Result, error) {
		if calls.Add(1) == 1 {
			close(started)
		}
		<-release
		return host.Result{Payload: json.RawMessage(`{"version":"1","values":[{"value":"one"}]}`)}, nil
	})
	var wg sync.WaitGroup
	for i := range 16 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			r, err := e.Complete(host.Request{ID: int64(i), Provider: "carapace", CWD: `C:\work`, Args: []string{"go", "v"}})
			if err != nil || len(r.Payload) == 0 {
				t.Error(r, err)
			}
		}()
	}
	<-started
	close(release)
	wg.Wait()
	if calls.Load() != 1 {
		t.Fatal(calls.Load())
	}
}

func TestCacheExclusions(t *testing.T) {
	for _, r := range []host.Result{
		{}, {Error: "invalid"}, {Values: make([]host.Candidate, 501)},
		{Values: []host.Candidate{{Value: strings.Repeat("x", maxBytes+1)}}},
		{Payload: json.RawMessage(`{"values":[{}],"messages":["warn"]}`)},
		{Payload: json.RawMessage(`{"values":[]}`)},
	} {
		if cacheable(r) {
			t.Fatal("unsafe result was cacheable")
		}
	}
}
