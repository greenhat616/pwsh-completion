package main

import (
	"regexp"
	"strings"
)

// Keep the executable vocabulary closed. An arbitrary Zsh function name is
// never resolved as a PowerShell command. Extension hooks are explicit.
var helpers = map[string]string{
	"_files": "file", "_path_files": "file", "_directories": "directory", "_default": "file",
	"_ports": "ports", "_hosts": "hosts", "_ssh_hosts": "hosts", "_user_at_host": "hosts", "_hosts_or_domains": "hosts",
	"_pids": "pids", "_process_names": "processes", "_processes": "processes",
	"_parameters": "environment", "_vars": "environment", "_command_names": "commands", "_normal": "commands",
	"_net_interfaces": "interfaces", "_users": "users", "_groups": "groups", "_signals": "signals",
	"_file_systems": "filesystems", "_locales": "cultures", "_time_zone": "zones", "_services": "services",
	"_bind_addresses": "addresses", "_functions": "functions", "_aliases": "aliases",
	"__git_branch_names": "git-heads", "__git_heads": "git-heads", "__git_tag_names": "git-tags",
	"__git_remote_names": "git-remotes", "__git_remotes": "git-remotes", "__git_revisions": "git-refs",
	"__git_heads_remote": "git-remote-refs", "__git_remote_branch_names_noprefix": "git-remote-short",
}
var optionalSuffix = regexp.MustCompile("^\\*\\.([a-zA-Z0-9_]+)\\(\\|([a-zA-Z0-9|]+)\\)$")
var globRE = regexp.MustCompile("^[A-Za-z0-9_.*?+-]+$")
var stateRE = regexp.MustCompile("^->([-a-zA-Z0-9_]+)$")
var funcRE = regexp.MustCompile("^_[a-zA-Z0-9_-]+$")

func splitAction(s string) (string, string, bool) {
	if strings.HasPrefix(s, "_values ") || strings.HasPrefix(s, "_alternative ") || strings.HasPrefix(s, "((") {
		return s, "", false
	}
	return strings.Cut(s, ":")
}
func fileAction(t []string) (Argument, bool) {
	spec := Argument{Kind: "file"}
	for i := 1; i < len(t); i++ {
		switch t[i] {
		case "-/":
			spec.Kind = "directory"
		case "-g":
			if i+1 == len(t) {
				return Argument{}, false
			}
			i++
			g := strings.TrimSuffix(t[i], "(-.)")
			g = strings.ReplaceAll(g, "(#i)", "")
			if strings.HasPrefix(g, "*.{") && strings.HasSuffix(g, "}") {
				g = "*.(" + strings.ReplaceAll(g[3:len(g)-1], ",", "|") + ")"
			}
			if m := optionalSuffix.FindStringSubmatch(g); m != nil {
				g = "*.(" + m[1] + "|" + m[1] + strings.ReplaceAll(m[2], "|", "|"+m[1]) + ")"
			}
			if strings.HasPrefix(g, "*.(") && strings.HasSuffix(g, ")") {
				for _, ext := range strings.Split(g[3:len(g)-1], "|") {
					if !globRE.MatchString(ext) {
						return Argument{}, false
					}
					spec.Values = append(spec.Values, "*."+ext)
				}
			} else if globRE.MatchString(g) {
				spec.Values = append(spec.Values, g)
			} else {
				return Argument{}, false
			}
		case "-f", "-.":
		default:
			return Argument{}, false
		}
	}
	return spec, true
}
func valuesFrom(t []string, strip bool) (Argument, bool) {
	var values []string
	seen := map[string]bool{}
	for _, s := range t {
		if strip {
			if strings.HasPrefix(s, "(") {
				_, s, _ = strings.Cut(s, ")")
			}
			s = strings.TrimPrefix(s, "*")
			s, _, _ = strings.Cut(s, "[")
			s, _, _ = strings.Cut(s, ":")
		}
		if s != "" && literal.MatchString(s) && !seen[s] {
			values = append(values, s)
			seen[s] = true
		}
	}
	return Argument{Kind: "enum", Values: values}, len(values) > 0
}
func alternative(parts []Argument) (Argument, bool) {
	if len(parts) == 0 {
		return Argument{}, false
	}
	if len(parts) == 1 {
		return parts[0], true
	}
	return Argument{Kind: "alternative", Parts: parts}, true
}
func actionSpec(action string, depth int) (Argument, bool) {
	if depth > 5 || action == "" {
		return Argument{}, false
	}
	if m := stateRE.FindStringSubmatch(action); m != nil {
		return Argument{Kind: "hook", Provider: m[1]}, true
	}
	if strings.HasPrefix(action, "((") && strings.HasSuffix(action, "))") {
		t, _ := words(action[2 : len(action)-2])
		return valuesFrom(t, true)
	}
	if !strings.HasPrefix(action, "_") && !strings.HasPrefix(action, "compadd ") {
		return Argument{}, false
	}
	t, skip := words(action)
	if len(t) == 0 || skip != 0 {
		return Argument{}, false
	}
	fn := t[0]
	t = t[1:]
	switch fn {
	case "_files", "_path_files":
		return fileAction(append([]string{fn}, t...))
	case "_sub_commands":
		return valuesFrom(t, true)
	case "_alternative":
		var parts []Argument
		for _, item := range t {
			s := strings.SplitN(item, ":", 3)
			if len(s) != 3 {
				continue
			}
			if a, ok := actionSpec(strings.TrimSpace(s[2]), depth+1); ok {
				parts = append(parts, a)
			}
		}
		return alternative(parts)
	case "_sequence", "_values":
		sep := ""
		if fn == "_sequence" {
			sep = ","
		}
		for len(t) > 0 && strings.HasPrefix(t[0], "-") {
			key := t[0]
			t = t[1:]
			if key == "-s" || key == "-S" || key == "-M" || key == "-O" || key == "-P" {
				if len(t) == 0 {
					return Argument{}, false
				}
				if key == "-s" {
					sep = t[0]
				}
				t = t[1:]
			}
		}
		if sep != "" && sep != "," && sep != ":" && sep != "+" {
			return Argument{}, false
		}
		var a Argument
		var ok bool
		if fn == "_sequence" {
			a, ok = actionSpec(strings.Join(t, " "), depth+1)
		} else if len(t) > 1 {
			a, ok = valuesFrom(t[1:], true)
		}
		a.Separator = sep
		return a, ok
	case "compadd":
		if len(t) > 1 && t[0] == "--" {
			return valuesFrom(t[1:], false)
		}
	case "_wanted", "_requested":
		for i, s := range t {
			if strings.HasPrefix(s, "_") || s == "compadd" {
				return actionSpec(strings.Join(t[i:], " "), depth+1)
			}
		}
	}
	if kind, ok := helpers[fn]; ok {
		return Argument{Kind: kind}, true
	}
	if funcRE.MatchString(fn) {
		return Argument{Kind: "hook", Provider: fn}, true
	}
	return Argument{}, false
}
func useful(a Argument) bool {
	if a.Kind == "alternative" {
		for _, p := range a.Parts {
			if useful(p) {
				return true
			}
		}
		return false
	}
	return a.Kind != "" && a.Kind != "text" && a.Kind != "hook"
}
