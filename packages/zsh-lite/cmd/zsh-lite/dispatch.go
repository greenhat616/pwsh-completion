package main

import "strings"

// A literal command list plus a case over the selected command. Restrict
// this to advertised commands and explicit arms. Zsh ;| allows re-testing.
func lowerDispatch(root *Rule, lines []statement, vars map[string][]string) {
	first := root.Positions["1"]
	if first.Kind != "enum" || len(first.Values) > 128 {
		return
	}
	for i, st := range lines {
		key := strings.ReplaceAll(st.s, "\"", "")
		if key != "case $words[1] in" && key != "case $words[2] in" && key != "case $line[1] in" {
			continue
		}
		end := i + 1
		for end < len(lines) && !(lines[end].level == st.level && lines[end].s == "esac") {
			end++
		}
		if end == len(lines) {
			continue
		}
		suffix := ""
		if end+1 < len(lines) && strings.HasPrefix(lines[end+1].s, "_arguments ") {
			suffix = lines[end+1].s
		}
		for _, cmd := range first.Values {
			if !command.MatchString(cmd) {
				continue
			}
			local := map[string][]string{}
			for k, v := range vars {
				local[k] = v[:len(v):len(v)]
			}
			active, matched := false, false
			depth := -1
			call := ""
			for j := i + 1; j < end; j++ {
				l := lines[j]
				if l.s == ";;" || l.s == ";|" {
					if active && l.s == ";;" {
						break
					}
					active = false
					continue
				}
				if label := armName.FindStringSubmatch(l.s); label != nil && (depth < 0 || l.level == depth) {
					depth = l.level
					active = false
					for _, arm := range strings.Split(label[1], "|") {
						if arm == cmd {
							active = true
							matched = true
						}
					}
					if active && strings.HasPrefix(label[2], "_arguments ") {
						call = strings.TrimSuffix(label[2], ";;")
					}
					continue
				}
				if !active {
					continue
				}
				if arrayStart.MatchString(l.s) {
					j, _ = arrayAt(lines, j, local)
					continue
				}
				if strings.HasPrefix(l.s, "_arguments ") {
					call = l.s
					break
				}
			}
			if !matched {
				continue
			}
			if call == "" {
				call = suffix
			}
			if call == "" {
				continue
			}
			tokens, n := expandWords(strings.TrimPrefix(call, "_arguments "), local)
			child := Rule{Source: root.Source, Mode: "dispatch", Skipped: n + 1}
			child.parseTokens(tokens)
			if hasContent(child) {
				if root.Children == nil {
					root.Children = map[string]Rule{}
				}
				root.Children[cmd] = child
			}
		}
		if len(root.Children) > 0 {
			return
		}
	}
}
