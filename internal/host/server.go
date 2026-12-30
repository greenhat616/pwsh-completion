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
)

const version = "zsh-host/1"

type request struct {
	ID   int64    `json:"id"`
	Args []string `json:"args"`
}

// Candidate is the insertion text and optional description shown by PSReadLine.
type Candidate struct {
	Value       string `json:"value"`
	Description string `json:"description,omitempty"`
}

type reply struct {
	ID      int64       `json:"id"`
	Version string      `json:"version"`
	Values  []Candidate `json:"values"`
	Error   string      `json:"error,omitempty"`
}

var (
	validName = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_.+-]*$`)
	validArg  = regexp.MustCompile(`^[\p{L}\p{N}_+./:@,=%-]*$`)
)

// Only simple words go to the interactive widget. A final empty word is
// significant: the cursor is positioned after a space.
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

// Serve handles requests in order. Invalid tokens reject one request.
// Stream and backend failures end the session to prevent reply misalignment.
func Serve(in io.Reader, out io.Writer, complete func(line, prefix string) ([]Candidate, error)) error {
	input := bufio.NewScanner(in)
	enc := json.NewEncoder(out)
	for input.Scan() {
		var q request
		if err := json.Unmarshal(input.Bytes(), &q); err != nil {
			return fmt.Errorf("decode request: %w", err)
		}
		res := reply{ID: q.ID, Version: version}
		line, err := toLine(q.Args)
		if err != nil {
			res.Error = err.Error()
		} else {
			res.Values, err = complete(line, q.Args[len(q.Args)-1])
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
