// Package zsh manages the embedded ZLE widget and its response frames.
package zsh

import (
	"bufio"
	"errors"
	"sort"
	"strings"
	"unicode"

	"github.com/greenhat616/pwsh-completion-host/internal/host"
)

// Always consume the END marker, even after the result cap has been reached.
func collect(out *bufio.Scanner, prefix string) ([]host.Candidate, error) {
	values := make([]host.Candidate, 0, 16)
	seen := map[string]bool{}
	for out.Scan() {
		line := out.Text()
		if line == "END" {
			sort.Slice(values, func(i, j int) bool { return values[i].Value < values[j].Value })
			return values, nil
		}
		item, ok := strings.CutPrefix(line, "ITEM\t")
		if !ok {
			return nil, errors.New("unexpected response")
		}
		v, d, _ := strings.Cut(item, "\t")
		if v == "" || !strings.HasPrefix(v, prefix) || seen[v] || len(values) >= 1000 ||
			strings.IndexFunc(v, unicode.IsControl) >= 0 {
			continue
		}
		seen[v] = true
		d = strings.Map(func(r rune) rune {
			if unicode.IsControl(r) {
				return ' '
			}
			return r
		}, d)
		values = append(values, host.Candidate{Value: v, Description: strings.TrimSpace(d)})
	}
	if err := out.Err(); err != nil {
		return nil, err
	}
	return nil, errors.New("Zsh disconnected")
}
