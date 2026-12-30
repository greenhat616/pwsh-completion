//go:build windows && amd64

// Package carapace keeps one stdio MCP worker for the most recently used directory.
package carapace

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

type Worker struct {
	mu       sync.Mutex
	exe, cwd string
	cmd      *exec.Cmd
	in       io.WriteCloser
	out      *bufio.Scanner
	seq      int64
}

func New(path string) *Worker { return &Worker{exe: path} }

func (w *Worker) stop() {
	if w.cmd == nil {
		return
	}
	_ = w.in.Close()
	_ = w.cmd.Process.Kill()
	_ = w.cmd.Wait()
	w.cmd = nil
}

func (w *Worker) Close() {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.stop()
}

func (w *Worker) call(method string, params any) (json.RawMessage, error) {
	w.seq++
	err := json.NewEncoder(w.in).Encode(map[string]any{
		"jsonrpc": "2.0", "id": w.seq, "method": method, "params": params,
	})
	if err != nil {
		return nil, err
	}
	var response struct {
		ID     int64
		Result json.RawMessage
	}
	if !w.out.Scan() || json.Unmarshal(w.out.Bytes(), &response) != nil || response.ID != w.seq || len(response.Result) == 0 {
		return nil, errors.New("bad MCP reply")
	}
	return response.Result, nil
}

func (w *Worker) start(cwd string) error {
	cmd := exec.Command(w.exe, "--mcp")
	cmd.Dir = cwd
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000}
	in, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		in.Close()
		return err
	}
	if err = cmd.Start(); err != nil {
		return err
	}
	w.cmd, w.in, w.out, w.cwd = cmd, in, bufio.NewScanner(out), cwd
	w.out.Buffer(nil, 4<<20)
	timer := time.AfterFunc(5*time.Second, func() { _ = cmd.Process.Kill() })
	defer timer.Stop()
	_, err = w.call("initialize", map[string]any{
		"protocolVersion": "2024-11-05", "capabilities": struct{}{},
		"clientInfo": map[string]string{"name": "pwsh-completion-host", "version": "2"},
	})
	if err != nil {
		return err
	}
	_, err = io.WriteString(in, `{"jsonrpc":"2.0","method":"notifications/initialized"}`+"\n")
	return err
}

func payload(data json.RawMessage) (json.RawMessage, error) {
	var result struct {
		IsError bool
		Content []struct{ Text string }
	}
	if json.Unmarshal(data, &result) != nil || result.IsError || len(result.Content) == 0 {
		return nil, errors.New("MCP tool error")
	}
	raw := json.RawMessage(result.Content[0].Text)
	var body struct{ Version string }
	if json.Unmarshal(raw, &body) != nil || body.Version == "" {
		return nil, errors.New("bad MCP payload")
	}
	return raw, nil
}

func (w *Worker) Complete(cwd string, args []string, bridge string) (json.RawMessage, int, error) {
	if !filepath.IsAbs(cwd) || len(cwd) < 3 || cwd[1] != ':' || !filepath.IsAbs(w.exe) || !strings.EqualFold(filepath.Base(w.exe), "carapace.exe") {
		return nil, 0, errors.New("invalid MCP location")
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.cmd == nil || w.cwd != cwd {
		w.stop()
		if err := w.start(cwd); err != nil {
			w.stop()
			return nil, 0, err
		}
	}
	proc := w.cmd.Process
	timer := time.AfterFunc(8*time.Second, func() { _ = proc.Kill() })
	defer timer.Stop()
	arguments := map[string]any{"args": args}
	if bridge != "" {
		arguments["bridge"] = bridge
	}
	data, err := w.call("tools/call", map[string]any{"name": "complete_command", "arguments": arguments})
	if err != nil {
		w.stop()
		return nil, 0, err
	}
	raw, err := payload(data)
	return raw, w.cmd.Process.Pid, err
}
