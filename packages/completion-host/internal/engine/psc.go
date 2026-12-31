package engine

import (
	"encoding/json"
	"errors"
	"regexp"
	"sort"
	"strings"
	"unicode"

	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/host"
)

// Read only declarative names and text from a PSCompletions v6 language
// file. Never evaluate substitutions, commands, hooks or PowerShell code.
type pscNode struct {
	Name         string
	Alias        json.RawMessage
	Tip          json.RawMessage
	Next         json.RawMessage
	Option       json.RawMessage
	GlobalOption json.RawMessage `json:"global_option"`
}

var literal = regexp.MustCompile(`^(?:--?)?[a-zA-Z0-9_][a-zA-Z0-9_.:+-]*$`)

func textList(raw json.RawMessage) []string {
	var a []string
	if json.Unmarshal(raw, &a) == nil {
		return a
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return []string{s}
	}
	return nil
}

func children(raw json.RawMessage) []pscNode {
	var v []pscNode
	if json.Unmarshal(raw, &v) != nil {
		return nil
	}
	return v
}

func compilePSC(cmd string, data []byte) (snapshot, error) {
	var root pscNode
	if err := json.Unmarshal(data, &root); err != nil {
		return snapshot{}, err
	}
	s := snapshot{Name: cmd, Groups: map[string]group{}}
	globals := children(root.GlobalOption)
	count := 0
	var walk func(string, pscNode, int) error
	walk = func(path string, parent pscNode, depth int) error {
		if depth > 16 {
			return errors.New("PSC nesting limit")
		}
		seen := map[string]bool{}
		nodes := append(children(parent.Next), children(parent.Option)...)
		for _, node := range append(nodes, globals...) {
			if !literal.MatchString(node.Name) {
				continue
			}
			tip := ""
			for _, v := range textList(node.Tip) {
				if v != "" && !strings.Contains(v, "{{") && strings.IndexFunc(v, unicode.IsControl) < 0 {
					tip = v
					break
				}
			}
			for _, name := range append([]string{node.Name}, textList(node.Alias)...) {
				if seen[name] || !literal.MatchString(name) {
					continue
				}
				seen[name] = true
				count++
				if count > 50000 {
					return errors.New("PSC size limit")
				}
				key := path
				if strings.HasPrefix(name, "--") {
					key += "--"
				} else if strings.HasPrefix(name, "-") {
					key += "-"
				}
				g := s.Groups[key]
				s.Groups[key] = append(g, ranked{host.Candidate{Value: name, Description: tip}, len(g)})
			}
			if !strings.HasPrefix(node.Name, "-") && (len(node.Next) > 0 || len(node.Option) > 0) {
				if err := walk(path+node.Name+" ", node, depth+1); err != nil {
					return err
				}
			}
		}
		return nil
	}
	if err := walk(cmd+" ", root, 0); err != nil {
		return snapshot{}, err
	}
	for _, g := range s.Groups {
		sort.Slice(g, func(i, j int) bool { return g[i].Value < g[j].Value })
	}
	return s, nil
}
