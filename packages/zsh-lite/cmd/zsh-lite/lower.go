package main

import (
	"path"
	"path/filepath"
	"regexp"
	"strings"
)

// This pass selects root declarations and explicitly selected literal arms.
// Never flatten the whole source: an inner _arguments can belong to an
// unrelated state machine, OS, shell, subcommand or function.
var (
	versionPattern = regexp.MustCompile("^([a-zA-Z0-9_-]+)\\[0-9.\\]#$")
	arrayStart     = regexp.MustCompile("^([a-zA-Z_][a-zA-Z_0-9]*)(\\+?)=\\((.*)$")
	arrayRef       = regexp.MustCompile("^\\$\\{?([a-zA-Z_][a-zA-Z0-9_]*)(?:\\[@\\])?\\}?$")
	funcStart      = regexp.MustCompile("^(?:function\\s+)?(_[A-Za-z0-9_+.-]+)\\s*\\(\\)\\s*\\{?\\s*$")
	armName        = regexp.MustCompile("^\\(?([A-Za-z0-9_+.|*-]+)\\)\\s*(.*)$")
	cleanName      = regexp.MustCompile("^[a-zA-Z0-9_+-]+$")
)

func commandNames(header string) []string {
	fields := strings.Fields(header)[1:]
	var out []string
	for i, v := range fields {
		if strings.HasPrefix(v, "#") {
			break
		}
		if v == "-P" && i+1 < len(fields) {
			if m := versionPattern.FindStringSubmatch(fields[i+1]); m != nil {
				out = append(out, m[1])
			}
			break
		}
		if strings.HasPrefix(v, "-") {
			break
		}
		if command.MatchString(v) {
			out = append(out, v)
		}
	}
	return out
}

type statement struct {
	level int
	s     string
}

var declArray = regexp.MustCompile("^(?:local|typeset|declare)\\s+(?:-[A-Za-z]+\\s+)?(?:\\w+\\s+)*([a-zA-Z_]\\w*=\\(.*)$")
var hereDesc = regexp.MustCompile("(?s)'\\(\\s*\\n([^']+?)\\n\\s*\\)'")
var multiline = regexp.MustCompile("(?s)'([^'\\n]*\\(\\(\\s*\\n[^']+?\\)\\)[^']*)'")

func statements(text string) []statement {
	text = strings.ReplaceAll(text, "\r\n", "\n")
	for _, re := range []*regexp.Regexp{hereDesc, multiline} {
		text = re.ReplaceAllStringFunc(text, func(s string) string { return strings.ReplaceAll(s, "\n", " ") })
	}
	var out []statement
	for _, line := range strings.Split(strings.ReplaceAll(strings.ReplaceAll(text, "\r\n", "\n"), "\\\n", ""), "\n") {
		s := strings.TrimSpace(line)
		if s == "" || strings.HasPrefix(s, "#") {
			continue
		}
		level := len(line) - len(strings.TrimLeft(line, " \t"))
		if m := declArray.FindStringSubmatch(s); m != nil {
			s = m[1]
		}
		out = append(out, statement{level, s})
	}
	return out
}
func functions(all []statement) ([]statement, map[string][]statement) {
	var top []statement
	funcs := map[string][]statement{}
	for i := 0; i < len(all); i++ {
		l := all[i]
		m := funcStart.FindStringSubmatch(l.s)
		if l.level != 0 || m == nil {
			top = append(top, l)
			continue
		}
		j := i + 1
		if !strings.HasSuffix(l.s, "{") {
			if j >= len(all) || all[j].s != "{" {
				continue
			}
			j++
		}
		start := j
		for j < len(all) && !(all[j].level == 0 && all[j].s == "}") {
			j++
		}
		if j == len(all) {
			break
		}
		body := all[start:j]
		if len(body) > 0 {
			delta := body[0].level
			for k := range body {
				body[k].level -= delta
			}
			funcs[m[1]] = body
		}
		i = j
	}
	return top, funcs
}

// Only a complete reference to an already parsed data array can substitute.
// Ignore dynamic words individually, preserving unrelated literal specs.
func expandWords(s string, arrays map[string][]string) ([]string, int) {
	out := []string{}
	skips := 0
	start := -1
	var q byte
	nest := 0
	flush := func(i int) bool {
		if start < 0 {
			return true
		}
		raw := s[start:i]
		start = -1
		if raw == "&&" || raw == "||" || strings.HasPrefix(raw, "#") {
			return false
		}
		if m := arrayRef.FindStringSubmatch(strings.Trim(raw, "\"")); m != nil {
			if v, ok := arrays[m[1]]; ok && len(out)+len(v) < 4096 {
				out = append(out, v...)
			} else {
				skips++
			}
		} else {
			v, n := words(raw)
			skips += n
			out = append(out, v...)
		}
		return len(out) < 4096
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if q == 0 && nest == 0 && (c == ' ' || c == '\t') {
			if !flush(i) {
				return out, skips
			}
			continue
		}
		if start < 0 {
			start = i
		}
		if c == '\\' && q != '\'' {
			i++
			continue
		}
		if q != 0 {
			if c == q {
				q = 0
			}
			continue
		}
		if c == '"' || c == '\'' || c == '`' {
			q = c
			continue
		}
		if c == '(' || c == '{' {
			nest++
		}
		if (c == ')' || c == '}') && nest > 0 {
			nest--
		}
	}
	if q == 0 && nest == 0 {
		flush(len(s))
	} else {
		skips++
	}
	return out, skips
}

func selectScope(lines []statement, name, variant string) []statement {
	var out []statement
	for i := 0; i < len(lines); i++ {
		line := lines[i]
		if line.level != 0 {
			continue
		}
		normalized := strings.ReplaceAll(line.s, "\"", "")
		if normalized == "case $service in" || normalized == "case $variant in" {
			want := name
			if strings.Contains(normalized, "variant") {
				want = variant
			}
			active := false
			level := -1
			for i++; i < len(lines); i++ {
				b := lines[i]
				if b.s == "esac" && b.level == 0 {
					break
				}
				if strings.HasPrefix(b.s, ";;") {
					active = false
					continue
				}
				if m := armName.FindStringSubmatch(b.s); m != nil && !active {
					for _, s := range strings.Split(m[1], "|") {
						matched, _ := path.Match(s, want)
						if want != "" && (s == want || matched && s != "*" && !strings.Contains(s, "**")) {
							active = true
							level = -1
						}
					}
					if active && m[2] != "" {
						out = append(out, statement{0, strings.TrimSuffix(m[2], ";;")})
					}
					continue
				}
				if active {
					if level < 0 {
						level = b.level
					}
					b.level -= level
					out = append(out, b)
				}
			}
			continue
		}
		pick := strings.HasPrefix(normalized, "if ") && strings.Contains(normalized, "_pick_variant ") && variant != "" && strings.Contains(normalized, " "+variant+"=")
		isGNU := strings.HasPrefix(normalized, "if [[ $is_gnu == gnu ]]") && variant == "gnu"
		service := strings.HasPrefix(normalized, "if [[ $service == "+name+" ]]")
		if pick || isGNU || service {
			first := true
			if strings.Contains(normalized, "! _pick_variant") {
				first = !first
			}
			active := first
			level := -1
			for i++; i < len(lines); i++ {
				b := lines[i]
				if b.level == 0 && b.s == "fi" {
					break
				}
				if b.level == 0 && b.s == "else" {
					active = !first
					level = -1
					continue
				}
				if b.level == 0 && strings.HasPrefix(b.s, "elif ") {
					active = false
					continue
				}
				if active && b.level > 0 {
					if level < 0 {
						level = b.level
					}
					b.level -= level
					out = append(out, b)
				}
			}
			continue
		}
		// Do not promote column-zero commands inside an unresolved block.
		end := ""
		if strings.HasPrefix(normalized, "case ") && strings.HasSuffix(normalized, " in") {
			end = "esac"
		}
		if strings.HasPrefix(normalized, "if ") && !strings.Contains(normalized, "; fi") {
			end = "fi"
		}
		if end != "" {
			for j := i + 1; j < len(lines); j++ {
				if lines[j].level == 0 && lines[j].s == end {
					i = j
					break
				}
			}
			continue
		}
		out = append(out, line)
		if arrayStart.MatchString(line.s) && !strings.HasSuffix(line.s, ")") {
			for i+1 < len(lines) && lines[i+1].level != 0 {
				i++
				out = append(out, lines[i])
			}
		}
	}
	return out
}

func arrayAt(lines []statement, i int, vars map[string][]string) (int, int) {
	m := arrayStart.FindStringSubmatch(lines[i].s)
	if m == nil {
		return i, 0
	}
	key := m[1]
	text := strings.TrimSpace(m[3])
	var values []string
	if m[2] == "+" {
		values = vars[key]
	}
	skipped := 0
	for {
		finished := strings.HasSuffix(text, ")") || strings.HasPrefix(text, ") #")
		if strings.HasPrefix(text, ") #") {
			text = ""
		} else if finished {
			text = strings.TrimSuffix(text, ")")
		}
		v, n := expandWords(text, vars)
		skipped += n
		if len(values)+len(v) > 4096 {
			return i, skipped + 1
		}
		values = append(values, v...)
		if finished {
			vars[key] = values
			break
		}
		if i+1 >= len(lines) || lines[i+1].level == 0 && !strings.HasPrefix(lines[i+1].s, ")") {
			return i, skipped + 1
		}
		i++
		text = lines[i].s
	}
	return i, skipped
}
func hasContent(r Rule) bool {
	if len(r.Flags) > 0 || len(r.Children) > 0 {
		return true
	}
	for _, a := range r.Positions {
		if useful(a) {
			return true
		}
	}
	return false
}

func lowerScope(all []statement, source, name, variant string) Rule {
	r := Rule{Source: source, Mode: "scoped", Skipped: 1}
	lines := selectScope(all, name, variant)
	vars := map[string][]string{}
	var fallback Argument
	for i := 0; i < len(lines); i++ {
		if lines[i].level != 0 {
			continue
		}
		s := lines[i].s
		if arrayStart.MatchString(s) {
			j, n := arrayAt(lines, i, vars)
			i = j
			r.Skipped += n
			continue
		}
		fn, tail, _ := strings.Cut(strings.ReplaceAll(s, "\t", " "), " ")
		if fn == "_arguments" || fn == "_x_arguments" || fn == "_xt_arguments" {
			tokens, n := expandWords(tail, vars)
			r.Skipped += n
			r.parseTokens(tokens)
			break
		}
		if a, ok := statementAction(s, vars); ok && useful(a) {
			fallback = a
		}
	}
	if len(r.Positions) == 0 && useful(fallback) {
		r.Positions = map[string]Argument{"*": fallback}
	}
	resolveActions(&r, all, vars)
	if len(r.Positions["1"].Values) > 0 {
		lowerDispatch(&r, all, vars)
	}
	return r
}
func lower(text, source, name, variant string) (Rule, string) {
	top, funcs := functions(statements(text))
	base := strings.TrimPrefix(filepath.Base(source), "_")
	body := top
	if fn := funcs["_"+name]; len(fn) > 0 {
		body = fn
	} else if fn := funcs["_"+base]; len(fn) > 0 {
		body = fn
	}
	r := lowerScope(body, source, name, variant)
	if !hasContent(r) && strings.Contains(text, "CURRENT == 2") {
		for i, l := range body {
			if l.s == "if (( CURRENT == 2 )); then" && i+1 < len(body) && strings.HasPrefix(body[i+1].s, "_describe ") {
				if a, ok := statementAction(body[i+1].s, nil); ok {
					r.Positions = map[string]Argument{"1": a}
				}
				break
			}
		}
	}
	if !hasContent(r) {
		// These #compdef files ARE the named standard helpers. Reuse the
		// action semantics directly in place of the Unix inventory calls.
		switch source {
		case "Unix/_hosts", "Unix/_pids", "Unix/_directories":
			r.Mode = "native"
			r.Positions = map[string]Argument{"*": {Kind: helpers["_"+base]}}
		case "Unix/_go":
			if name == "gofmt" || name == "gccgo" {
				r.Mode = "native"
				r.Positions = map[string]Argument{"*": {Kind: "file", Values: []string{"*.go"}}}
			}
		}
	}
	if name == base {
		for fn, sub := range funcs {
			cmd, match := strings.CutPrefix(fn, "_"+name+"-")
			if !match || !command.MatchString(cmd) || !strings.Contains(text, "_"+name+"-$") {
				continue
			}
			subrule := lowerScope(sub, source, cmd, variant)
			if !hasContent(subrule) {
				continue
			}
			if r.Children == nil {
				r.Children = map[string]Rule{}
			}
			r.Children[cmd] = subrule
		}
	}
	// Native adapters are reported separately from compiled syntax.
	if source == "Unix/_npm" && name == "npm" && strings.Contains(text, "npm completion") {
		r.Mode = "native"
		r.Children = map[string]Rule{}
		for _, sub := range []string{"run", "run-script"} {
			r.Children[sub] = Rule{Source: source, Mode: "native", Positions: map[string]Argument{"1": {Kind: "npm-scripts"}}}
		}
	}
	if !hasContent(r) {
		return r, "no supported scoped declaration"
	}
	return r, ""
}
