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

type request struct {
	Provider string   `json:"provider,omitempty"`
	Bridge   string   `json:"bridge,omitempty"`
	ID       int64    `json:"id"`
	Args     []string `json:"args"`
	CWD      string   `json:"cwd,omitempty"`
}

type Candidate struct {
	Value       string `json:"value"`
	Description string `json:"description,omitempty"`
}

type Result struct {
	Values    []Candidate `json:"values"`
	ZLEMicros int64       `json:"zleUs,omitempty"`
}
type reply struct {
	Payload   json.RawMessage `json:"payload,omitempty"`
	WorkerPID int             `json:"workerPid,omitempty"`
	ID        int64           `json:"id"`
	Version   string          `json:"version"`
	Result
	HostMicros int64  `json:"hostUs,omitempty"`
	Error      string `json:"error,omitempty"`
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

func Serve(in io.Reader, out io.Writer, complete func(string, string) ([]Candidate, error)) error {
	return ServeShared(in, out, nil, func(_, line, prefix string) (Result, error) {
		values, err := complete(line, prefix)
		return Result{Values: values}, err
	})
}

// ServeShared preserves per-connection request order. The backend coordinates
// requests from separate clients and must apply cwd before running completion.
func ServeShared(in io.Reader, out io.Writer, mcp MCPBackend, complete Backend) error {
	input := bufio.NewScanner(in)
	enc := json.NewEncoder(out)
	for input.Scan() {
		var q request
		if err := json.Unmarshal(input.Bytes(), &q); err != nil {
			return fmt.Errorf("decode request: %w", err)
		}
		res := reply{ID: q.ID, Version: version}
		if q.Provider == "carapace" && mcp != nil && len(q.Args) >= 2 && validName.MatchString(q.Args[0]) && (q.Bridge == "" || validName.MatchString(q.Bridge)) && q.Bridge != "zsh" {
			started := time.Now()
			var err error
			res.Payload, res.WorkerPID, err = mcp(q.CWD, q.Args, q.Bridge)
			res.HostMicros = time.Since(started).Microseconds()
			if err != nil {
				res.Error = "Carapace failed"
			}
			if err := enc.Encode(res); err != nil {
				return err
			}
			continue
		}
		if q.Provider != "" {
			return errors.New("invalid completion provider")
		}
		line, err := toLine(q.Args)
		if err != nil {
			res.Error = err.Error()
		} else {
			started := time.Now()
			res.Result, err = complete(q.CWD, line, q.Args[len(q.Args)-1])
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
