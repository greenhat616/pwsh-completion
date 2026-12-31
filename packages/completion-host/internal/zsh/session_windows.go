//go:build windows && amd64

package zsh

import (
	"bufio"
	_ "embed"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/host"
)

//go:embed session.zsh
var driver string

//go:embed widget.zsh
var widget string

// Session owns the private Zsh process for a single host.
type Session struct {
	cmd *exec.Cmd
	in  io.WriteCloser
	out *bufio.Scanner
	cwd string
}

// Start attaches this process to a Windows job before starting any children.
// The PowerShell caller provides the private runtime and enforces timeouts.
func Start(path string) (*Session, error) { return start(path, false) }

// StartShared confines the MSYS2 environment to the Zsh child.
func StartShared(path string) (*Session, error) { return start(path, true) }

func start(path string, shared bool) (*Session, error) {
	if !filepath.IsAbs(path) || !strings.EqualFold(filepath.Base(path), "zsh.exe") {
		return nil, errors.New("expected an absolute path to zsh.exe")
	}
	if err := ownProcessTree(); err != nil {
		return nil, fmt.Errorf("attach Windows job: %w", err)
	}
	const createNoWindow = 0x08000000
	cmd := exec.Command(path, "-f", "-c", strings.ReplaceAll(driver, "\r\n", "\n"))
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
	cmd.Env = append(os.Environ(), "PWSH_ZLE_INIT="+strings.ReplaceAll(widget, "\r\n", "\n"))
	if shared {
		bin := filepath.Dir(path)
		cmd.Env = append(cmd.Env, "PATH="+bin+";"+os.Getenv("PATH"), "TERM=xterm-256color", "XDG_CONFIG_HOME="+filepath.Join(bin, "..", "..", "config"))
	}
	in, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		in.Close()
		return nil, err
	}
	if err = cmd.Start(); err != nil {
		return nil, err
	}
	s := &Session{cmd: cmd, in: in, out: bufio.NewScanner(out)}
	if !s.out.Scan() || s.out.Text() != "READY" {
		_ = s.Close()
		return nil, errors.New("Zsh initialization failed")
	}
	return s, nil
}

// Complete writes one validated line. The driver sends Tab to ZLE.
func (s *Session) Complete(line, prefix string) ([]host.Candidate, error) {
	if _, err := fmt.Fprintln(s.in, line); err != nil {
		return nil, err
	}
	return collect(s.out, prefix)
}

// CompleteAt runs with a directory belonging to this request. Callers
// serialize both the directory change and the corresponding completion.
func (s *Session) CompleteAt(cwd, line, prefix string) (host.Result, error) {
	if cwd == "" {
		return host.Result{}, ErrDirectory
	}
	if cwd != s.cwd {
		frame, err := directoryFrame(cwd)
		if err != nil {
			return host.Result{}, err
		}
		line = frame + "\t" + line
	}
	if _, err := fmt.Fprintln(s.in, line); err != nil {
		return host.Result{}, err
	}
	var result host.Result
	var err error
	result.Values, err = readResults(s.out, prefix, &result.ZLEMicros)
	if err == nil {
		s.cwd = cwd
	} else {
		s.cwd = ""
	}
	return result, err
}

// Close requests a graceful shutdown. The job captures any remaining children.
func (s *Session) Close() error {
	_ = s.in.Close()
	timer := time.AfterFunc(time.Second, func() { _ = s.cmd.Process.Kill() })
	defer timer.Stop()
	return s.cmd.Wait()
}
