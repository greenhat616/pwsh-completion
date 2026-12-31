//go:build windows && amd64

// Package shared multiplexes local clients onto one interactive Zsh session.
package shared

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"sync"
	"sync/atomic"
	"time"

	"github.com/Microsoft/go-winio"
	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/carapace"
	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/engine"
	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/host"
	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/zsh"
	"golang.org/x/sys/windows"
)

var validKey = regexp.MustCompile(`^[A-F0-9]{64}$`)

// ListenPipe uses first-instance semantics and rejects remote clients. Set
// the owner explicitly so .NET CurrentUserOnly also works for administrators.
func listen(key string) (net.Listener, error) {
	if !validKey.MatchString(key) {
		return nil, errors.New("invalid pipe key")
	}
	account, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		return nil, err
	}
	sid := account.User.Sid.String()
	policy := "O:" + sid + "D:P(A;;GA;;;" + sid + ")"
	if windows.GetCurrentProcessToken().IsElevated() {
		policy += "S:(ML;;NW;;;HI)"
	}
	return winio.ListenPipe(`\\.\pipe\pwsh-completion-v2-`+key, &winio.PipeConfig{
		SecurityDescriptor: policy, InputBufferSize: 65536, OutputBufferSize: 65536,
	})
}

type service struct {
	mu          sync.Mutex
	clientCount atomic.Int32
	ready       chan struct{}
	session     *zsh.Session
	mcp         *carapace.Worker
	router      *engine.Engine
}

func (s *service) complete(cwd, line, prefix string) (host.Result, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	// Bound a stuck plugin independently of the client-side read deadline.
	// A broken session is never reused by a different client.
	watchdog := time.AfterFunc(12*time.Second, func() { os.Exit(2) })
	defer watchdog.Stop()
	result, err := s.session.CompleteAt(cwd, line, prefix)
	if err != nil && !errors.Is(err, zsh.ErrDirectory) {
		os.Exit(2)
	}
	return result, err
}

func (s *service) handle(conn net.Conn) {
	defer s.clientCount.Add(-1)
	defer conn.Close()
	<-s.ready
	if err := json.NewEncoder(conn).Encode(map[string]any{"pid": os.Getpid(), "protocol": 2}); err != nil {
		return
	}
	_ = host.ServeEngine(conn, conn, s.router.Complete)
}

// Run holds one listener per environment and plugin. Only the winner of the
// first-instance race launches Zsh. A client disconnect releases its lease.
func Run(key, path, enginePath string) error {
	l, err := listen(key)
	if err != nil {
		return err
	}
	defer l.Close()
	s := &service{ready: make(chan struct{})}
	accepted := make(chan net.Conn)
	done := make(chan struct{})
	defer close(done)
	go func() {
		defer close(accepted)
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			select {
			case accepted <- c:
			case <-done:
				c.Close()
				return
			}
		}
	}()
	startup := time.AfterFunc(12*time.Second, func() { os.Exit(2) })
	s.mcp = carapace.New(enginePath)
	defer s.mcp.Close()
	s.session, err = zsh.StartShared(path)
	if err != nil {
		return err
	}
	defer s.session.Close()
	// Exercise the widget with an internal empty completer. No CLI is probed.
	if _, err = s.session.Complete("pwsh-completion-probe --p", "--p"); err != nil {
		return fmt.Errorf("warmup: %w", err)
	}
	startup.Stop()
	s.router = engine.New(filepath.Dir(enginePath), host.Dynamic(s.mcp.Complete, s.complete))
	close(s.ready)
	ticker := time.NewTicker(100 * time.Millisecond)
	defer ticker.Stop()
	until := time.Now().Add(5 * time.Second)
	for {
		select {
		case c, ok := <-accepted:
			if !ok {
				return errors.New("listener closed")
			}
			s.clientCount.Add(1)
			until = time.Now().Add(600 * time.Millisecond)
			go s.handle(c)
		case now := <-ticker.C:
			if s.clientCount.Load() != 0 {
				until = now.Add(600 * time.Millisecond)
			} else if now.After(until) {
				return nil
			}
		}
	}
}
