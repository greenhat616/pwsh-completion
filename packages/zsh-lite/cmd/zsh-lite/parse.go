package main

import (
	"regexp"
	"strconv"
	"strings"
	"unicode"
)

// This lexer deliberately has no evaluation step. Only literal unquoted
// brace alternatives are expanded. An unrecognized word is discarded.
func words(line string) ([]string, int) {
	var out []string
	var q byte
	parts := []string{""}
	bad, started := false, false
	skipped := 0
	add := func(s string) {
		for i := range parts {
			parts[i] += s
		}
	}
	flush := func() {
		if started {
			if bad {
				skipped++
			} else {
				out = append(out, parts...)
			}
		}
		parts = []string{""}
		bad = false
		started = false
	}
	for i := 0; i < len(line); i++ {
		ch := line[i]
		if len(parts[0]) > 4096 {
			return nil, skipped + 1
		}
		if q != '\'' && (ch == '`' || strings.HasPrefix(line[i:], "$(")) {
			return nil, skipped + 1
		}
		if q == 0 && (ch == ' ' || ch == '\t') {
			flush()
			continue
		}
		if !started && (ch == '#' || strings.HasPrefix(line[i:], "&&") || strings.HasPrefix(line[i:], "||")) {
			break
		}
		started = true
		if q != 0 && ch == q {
			q = 0
			continue
		}
		if q == 0 && (ch == '\'' || ch == '"') {
			q = ch
			continue
		}
		if ch == '\\' && q != '\'' {
			if i+1 == len(line) {
				bad = true
				break
			}
			if q == '"' && !strings.ContainsRune("\\\"$`", rune(line[i+1])) {
				add("\\")
				continue
			}
			i++
			add(line[i : i+1])
			continue
		}
		if q != '\'' && (ch == '$' || ch == '`') {
			// A simple variable inside an option description affects only the tip.
			if ch == '$' && q == '"' && strings.Contains(parts[0], "[") && !strings.Contains(parts[0], "]") && i+1 < len(line) && isLetter(line[i+1]) {
				for i+1 < len(line) && isLetter(line[i+1]) {
					i++
				}
				continue
			}
			bad = true
		}
		if q == 0 && ch == '{' {
			j := strings.IndexByte(line[i:], '}')
			if j > 0 && braceRE.MatchString(line[i+1:i+j]) {
				choices := strings.Split(line[i+1:i+j], ",")
				if len(parts)*len(choices) > 32 {
					bad = true
					continue
				}
				var expanded []string
				for _, p := range parts {
					for _, c := range choices {
						expanded = append(expanded, p+c)
					}
				}
				parts = expanded
				i += j
				continue
			}
			bad = true
		}
		if q == 0 && strings.ContainsRune(";|&<>()", rune(ch)) {
			return nil, skipped + 1
		}
		add(line[i : i+1])
	}
	if q != 0 {
		bad = true
	}
	flush()
	return out, skipped
}
func isLetter(b byte) bool { return b == '_' || b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' }

var (
	braceRE  = regexp.MustCompile("^[-A-Za-z0-9_.+=]*,[-A-Za-z0-9_.,+=]+$")
	literal  = regexp.MustCompile("^[-A-Za-z0-9_+.][A-Za-z0-9_+./:@-]*$")
	option   = regexp.MustCompile("^(-{1,2}[A-Za-z0-9?][A-Za-z0-9_.+-]*?)(=+|[+-])?$")
	position = regexp.MustCompile("^([1-9][0-9]*|[*]):(.*)$")
)

type Argument struct {
	Parts     []Argument `json:"parts,omitempty"`
	Separator string     `json:"separator,omitempty"`
	Provider  string     `json:"provider,omitempty"`
	Kind      string     `json:"kind"`
	Values    []string   `json:"values,omitempty"`
	Optional  bool       `json:"optional,omitempty"`
}
type Flag struct {
	Name     string     `json:"name"`
	Tip      string     `json:"tip,omitempty"`
	Attach   string     `json:"attach,omitempty"`
	Excludes []string   `json:"excludes,omitempty"`
	Group    string     `json:"group,omitempty"`
	Repeat   bool       `json:"repeat,omitempty"`
	Args     []Argument `json:"args,omitempty"`
}
type Rule struct {
	Children  map[string]Rule     `json:"children,omitempty"`
	Mode      string              `json:"mode,omitempty"`
	Source    string              `json:"source"`
	Flags     []Flag              `json:"flags,omitempty"`
	Positions map[string]Argument `json:"positions,omitempty"`
	Skipped   int                 `json:"skipped"`
}

func (r *Rule) argument(action string) Argument {
	if x, ok := actionSpec(strings.TrimSpace(action), 0); ok {
		return x
	}
	a := Argument{Kind: "text"}
	action = strings.TrimSpace(action)
	switch action {
	case "_files", "_path_files":
		a.Kind = "file"
	case "_directories", "_files -/", "_path_files -/":
		a.Kind = "directory"
	case "", " ":
	default:
		if strings.HasPrefix(action, "(") && strings.HasSuffix(action, ")") {
			vals := strings.Fields(action[1 : len(action)-1])
			for _, s := range vals {
				if !literal.MatchString(s) {
					r.Skipped++
					return a
				}
			}
			if len(vals) > 0 {
				a.Kind = "enum"
				a.Values = vals
				return a
			}
		}
		r.Skipped++
	}
	return a
}
func (r *Rule) parse(line string) {
	tokens, skips := words(line)
	r.Skipped += skips
	r.parseTokens(tokens)
}
func (r *Rule) parseTokens(tokens []string) {
	r.Positions = map[string]Argument{}
	group := ""
	var exclusive bool
	seen := map[string]bool{}
	started := false
	next := 1
	for i := 0; i < len(tokens); i++ {
		s := strings.ReplaceAll(tokens[i], "\\:", "\x00")
		if !started && (s == "-A" || s == "-O" || s == "-M") && i+1 < len(tokens) && !strings.Contains(tokens[i+1], "[") {
			i++
			continue
		}
		if s == "+" && i+1 < len(tokens) {
			i++
			group = strings.Trim(tokens[i], "()")
			exclusive = strings.HasPrefix(tokens[i], "(")
			started = true
			continue
		}
		if !started && (s == ":" || s == "--" || strings.HasPrefix(s, "-") && !strings.ContainsAny(s, "[:")) {
			continue
		}
		started = true
		f := Flag{Group: group}
		if rest, ok := strings.CutPrefix(s, "("); ok {
			excl, tail, ok := strings.Cut(rest, ")")
			if !ok {
				r.Skipped++
				continue
			}
			f.Excludes = strings.Fields(excl)
			s = tail
		}
		if exclusive {
			f.Excludes = append(f.Excludes, group)
		}
		if strings.HasPrefix(s, ":") {
			s = strconv.Itoa(next) + s
			next++
		}
		if m := position.FindStringSubmatch(s); m != nil {
			_, action, _ := strings.Cut(strings.TrimPrefix(m[2], ":"), ":")
			r.Positions[m[1]] = r.argument(action)
			if len(f.Excludes) > 0 {
				r.Skipped++
			}
			continue
		}
		if strings.HasPrefix(s, "*") {
			f.Repeat = true
			s = s[1:]
		}
		name, tail, tip := strings.Cut(s, "[")
		if tip {
			j := -1
			// A tip can contain nested brackets. The argument label can
			// also contain a default in brackets after the tip.
			depth := 0
			for k, c := range tail {
				if c == '[' {
					depth++
				}
				if c == ']' {
					if depth == 0 {
						j = k
						break
					}
					depth--
				}
			}
			if j < 0 {
				r.Skipped++
				continue
			}
			f.Tip = strings.TrimSpace(strings.ReplaceAll(tail[:j], "\x00", ":"))
			s = tail[j+1:]
		} else {
			var ok bool
			name, tail, ok = strings.Cut(s, ":")
			if !ok {
				r.Skipped++
				continue
			}
			s = ":" + tail
		}
		m := option.FindStringSubmatch(name)
		if m == nil || seen[m[1]] || strings.IndexFunc(f.Tip, unicode.IsControl) >= 0 {
			r.Skipped++
			continue
		}
		f.Name = m[1]
		f.Attach = m[2]
		for s != "" {
			if !strings.HasPrefix(s, ":") {
				r.Skipped++
				break
			}
			s = s[1:]
			optional := strings.HasPrefix(s, ":")
			s = strings.TrimPrefix(s, ":")
			_, act, found := strings.Cut(s, ":")
			if !found && strings.HasPrefix(s, "_") {
				act = s
			}
			action, remaining, more := splitAction(act)
			a := r.argument(action)
			a.Optional = optional
			f.Args = append(f.Args, a)
			s = ""
			if more {
				s = ":" + remaining
			}
		}
		if len(f.Args) == 0 {
			f.Attach = ""
		}
		seen[f.Name] = true
		r.Flags = append(r.Flags, f)
	}
}
