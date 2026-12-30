// Package host serves the line-delimited JSON protocol used by PowerShell.
package host

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"regexp"
	"strings"
	"time"
)

const version = "zsh-host/1"

type Request struct {
	Provider string   `json:"provider,omitempty"`
	Bridge   string   `json:"bridge,omitempty"`
	ID       int64    `json:"id"`
	Args     []string `json:"args"`
	CWD      string   `json:"cwd,omitempty"`
	Stamp    int64    `json:"stamp,omitempty"`
	Length   int64    `json:"length,omitempty"`
	Live     bool     `json:"live,omitempty"`
}

type Candidate struct {
	Value       string `json:"value"`
	Description string `json:"description,omitempty"`
}

type Result struct {
	Values     []Candidate     `json:"values"`
	ZLEMicros  int64           `json:"zleUs,omitempty"`
	Payload    json.RawMessage `json:"payload,omitempty"`
	WorkerPID  int             `json:"workerPid,omitempty"`
	Source     string          `json:"source,omitempty"`
	Cached     bool            `json:"cached,omitempty"`
	Groups     int             `json:"groups,omitempty"`
	Generation uint64          `json:"generation,omitempty"`
	Error      string          `json:"error,omitempty"`
}

type reply struct {
	ID      int64  `json:"id"`
	Version string `json:"version"`
	Result
	HostMicros int64 `json:"hostUs"`
}

var (
	validName = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_.+-]*$`)
	validArg  = regexp.MustCompile(`^[\p{L}\p{N}_+./:@,=%-]*$`)
)

func toLine(args []string) (string, error) {
	if len(args) < 2 || !validName.MatchString(args[0]) {
		return "", errors.New("invalid command")
	}
	for i, s := range args {
		if !validArg.MatchString(s) || (s == "" && i != len(args)-1) {
			return "", errors.New("unsupported token")
		}
	}
	line := strings.Join(args, " ")
	if len(line) > 2048 {
		return "", errors.New("line too long")
	}
	return line, nil
}

type MCPBackend func(cwd string, args []string, bridge string) (json.RawMessage, int, error)
type Backend func(cwd, line, prefix string) (Result, error)
type Handler func(Request) (Result, error)

func Serve(in io.Reader, out io.Writer, complete func(string, string) ([]Candidate, error)) error {
	return ServeEngine(in, out, Dynamic(nil, func(_, line, prefix string) (Result, error) {
		values, err := complete(line, prefix)
		return Result{Values: values}, err
	}))
}

func Dynamic(mcp MCPBackend, complete Backend) Handler {
	return func(q Request) (Result, error) {
		if q.Provider == "carapace" && mcp != nil && (q.Bridge == "" || validName.MatchString(q.Bridge)) && q.Bridge != "zsh" {
			raw, pid, err := mcp(q.CWD, q.Args, q.Bridge)
			if err != nil {
				return Result{Error: "Carapace failed"}, nil
			}
			return Result{Payload: raw, WorkerPID: pid, Source: "carapace"}, nil
		}
		if q.Provider != "" {
			return Result{Error: "invalid completion provider"}, nil
		}
		line, err := toLine(q.Args)
		if err != nil {
			return Result{Error: err.Error()}, nil
		}
		res, err := complete(q.CWD, line, q.Args[len(q.Args)-1])
		res.Source = "zsh"
		return res, err
	}
}

// ServeEngine preserves per-connection order. IDs and timings always belong
// to this request, including when the payload was computed by another client.
func ServeEngine(in io.Reader, out io.Writer, handler Handler) error {
	input := bufio.NewScanner(in)
	enc := json.NewEncoder(out)
	for input.Scan() {
		var q Request
		if err := json.Unmarshal(input.Bytes(), &q); err != nil {
			return fmt.Errorf("decode request: %w", err)
		}
		res := reply{ID: q.ID, Version: version}
		if len(q.Args) < 2 || !validName.MatchString(q.Args[0]) {
			res.Error = "invalid command"
		} else {
			started := time.Now()
			var err error
			res.Result, err = handler(q)
			res.HostMicros = time.Since(started).Microseconds()
			if err != nil {
				return fmt.Errorf("complete request %d: %w", q.ID, err)
			}
		}
		if err := enc.Encode(res); err != nil {
			return fmt.Errorf("encode reply: %w", err)
		}
	}
	return input.Err()
}
