package main

import (
	"regexp"
	"strings"
)

var declaration = regexp.MustCompile("(?:^|\\s)(_describe|_values|_files|_directories|_alternative|_pids|_command_names|_parameters|_hosts|_ssh_hosts|_net_interfaces|_users|_groups|compadd)(?:\\s|$)")

func statementAction(s string, vars map[string][]string) (Argument, bool) {
	s, _, _ = strings.Cut(s, " && ")
	s, _, _ = strings.Cut(s, " || ")
	s = strings.TrimSpace(s)
	if strings.HasPrefix(s, "_files ") || strings.HasPrefix(s, "_path_files ") {
		s = strings.NewReplacer("\"$@\"", "", "\"$expl[@]\"", "", "\"$expl\"", "", "$ext(-.)", "(-.)", "*.#i", "*.").Replace(s)
	}
	if !strings.HasPrefix(s, "_") && !strings.HasPrefix(s, "compadd ") {
		return Argument{}, false
	}
	t, _ := words(s)
	if len(t) == 0 {
		return Argument{}, false
	}
	if t[0] == "_describe" {
		for _, v := range t[1:] {
			if strings.HasPrefix(v, "(") && strings.HasSuffix(v, ")") {
				literals, _ := words(v[1 : len(v)-1])
				return valuesFrom(literals, true)
			}
		}
	}
	if t[0] == "_describe" || t[0] == "compadd" && strings.Contains(s, " -a ") {
		for _, k := range t[1:] {
			if v := vars[k]; len(v) > 0 {
				return valuesFrom(v, true)
			}
		}
		return Argument{}, false
	}
	if t[0] == "_wanted" || t[0] == "_requested" {
		for i, k := range t[1:] {
			if strings.HasPrefix(k, "_") || k == "compadd" {
				if k == "compadd" {
					for _, v := range t[i+2:] {
						if a := vars[v]; len(a) > 0 {
							return valuesFrom(a, true)
						}
					}
					// Identify specific standard helper arrays only.
					switch t[1] {
					case "interfaces":
						return Argument{Kind: "interfaces"}, true
					case "groups":
						return Argument{Kind: "groups"}, true
					case "users":
						return Argument{Kind: "users"}, true
					}
					return Argument{}, false
				}
				if k == "_files" || k == "_path_files" {
					return fileAction(t[i+1:])
				}
				if kind, ok := helpers[k]; ok {
					return Argument{Kind: kind}, true
				}
				return Argument{}, false
			}
		}
	}
	if t[0] == "_values" || t[0] == "_alternative" {
		expanded, _ := expandWords(s, vars)
		if len(expanded) < 2 {
			return Argument{}, false
		}
		for i, v := range expanded[1:] {
			expanded[i+1] = "'" + strings.ReplaceAll(v, "'", "'\\''") + "'"
		}
		s = strings.Join(expanded, " ")
	}
	return actionSpec(s, 0)
}

func resolveActions(r *Rule, body []statement, vars map[string][]string) {
	states := map[string][]statement{}
	inside := false
	level := 0
	label := ""
	labelLevel := -1
	for _, l := range body {
		s := strings.ReplaceAll(l.s, "\"", "")
		if !inside && (s == "case $state in" || s == "case $state[1] in") {
			inside = true
			level = l.level
			labelLevel = -1
			continue
		}
		if !inside {
			continue
		}
		if l.s == "esac" && l.level <= level {
			inside = false
			label = ""
			continue
		}
		if l.s == ";;" {
			if l.level <= labelLevel {
				label = ""
			}
			continue
		}
		if m := armName.FindStringSubmatch(l.s); m != nil && (labelLevel < 0 || l.level == labelLevel) {
			label = m[1]
			labelLevel = l.level
			l.s = strings.TrimSuffix(m[2], ";;")
		}
		if label != "" && l.s != "" {
			for _, k := range strings.Split(label, "|") {
				states[k] = append(states[k], l)
			}
		}
	}
	cache := map[string]Argument{}
	var resolve func(Argument) Argument
	resolve = func(a Argument) Argument {
		if a.Kind == "alternative" {
			for i, p := range a.Parts {
				a.Parts[i] = resolve(p)
			}
			return a
		}
		if a.Kind != "hook" {
			return a
		}
		if spec, ok := cache[a.Provider]; ok {
			return spec
		}
		lines := states[a.Provider]
		local := make(map[string][]string)
		for k, v := range vars {
			local[k] = v
		}
		var val Argument
		for i := 0; i < len(lines); i++ {
			s := lines[i].s
			if strings.HasPrefix(s, "case ") || strings.HasPrefix(s, "if ") {
				break
			}
			if arrayStart.MatchString(s) {
				i, _ = arrayAt(lines, i, local)
				continue
			}
			if spec, ok := statementAction(s, local); ok && useful(spec) {
				val = spec
				break
			}
		}
		// Bounded native implementations for well-known state/action pairs.
		// Unknown hooks stay inert unless the user provides a handler.
		source := r.Source
		switch {
		case source == "Unix/_git" && a.Provider == "branch-or-tree-ish-or-file":
			val = Argument{Kind: "alternative", Parts: []Argument{{Kind: "git-refs"}, {Kind: "file"}}}
		case source == "Unix/_git" && a.Provider == "file":
			val = Argument{Kind: "file"}
		case source == "Unix/_gzip" && a.Provider == "files":
			val = Argument{Kind: "file"}
		case source == "Unix/_vim" && a.Provider == "_vim_files":
			val = Argument{Kind: "file"}
		case source == "Unix/_rm" && a.Provider == "file":
			val = Argument{Kind: "file"}
		case source == "Unix/_git" && a.Provider == "branches":
			val = Argument{Kind: "git-heads"}
		case source == "Unix/_git" && a.Provider == "start-points":
			val = Argument{Kind: "git-refs"}
		case source == "Unix/_make" && a.Provider == "target":
			val = Argument{Kind: "make-targets"}
		case source == "Unix/_ssh" && a.Provider == "userhost":
			val = Argument{Kind: "hosts"}
		case source == "Zsh/_kill" && a.Provider == "processes":
			val = Argument{Kind: "pids"}
		}
		if !useful(val) {
			for _, l := range lines {
				if loc := declaration.FindStringSubmatch(l.s); loc != nil {
					switch loc[1] {
					case "_directories", "_pids", "_net_interfaces", "_command_names", "_ssh_hosts", "_hosts":
						val = Argument{Kind: helpers[loc[1]]}
					}
				}
				if useful(val) {
					break
				}
			}
		}
		if useful(val) {
			cache[a.Provider] = val
			return val
		}
		return a
	}
	for k, a := range r.Positions {
		r.Positions[k] = resolve(a)
	}
	for i, f := range r.Flags {
		for j, a := range f.Args {
			r.Flags[i].Args[j] = resolve(a)
		}
	}
}
