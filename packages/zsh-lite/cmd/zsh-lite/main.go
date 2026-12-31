// zsh-lite extracts a conservative data-only subset of Zsh's completion DSL.
package main

import (
	"crypto/sha256"
	"encoding/csv"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"
)

var command = regexp.MustCompile("^[a-zA-Z0-9][a-zA-Z0-9.+_-]*$")
var branch = regexp.MustCompile("^([a-zA-Z0-9_+.-]+)\\)$")

var wrapper = regexp.MustCompile("^(?:function[ \\t]+)?(_[A-Za-z0-9_.+-]+)[ \\t]*\\(\\)[ \\t]*\\{$")

func logical(src string) []string {
	src = strings.ReplaceAll(src, "\r\n", "\n")
	var result []string
	for _, line := range strings.Split(strings.ReplaceAll(src, "\\\n", ""), "\n") {
		line = strings.TrimSpace(line)
		if line != "" && !strings.HasPrefix(line, "#") {
			result = append(result, line)
		}
	}
	return result
}

func one(line string, source string) (Rule, string) {
	r := Rule{Source: source}
	head, tail, _ := strings.Cut(strings.ReplaceAll(line, "\t", " "), " ")
	switch head {
	case "_arguments":
		r.parse(strings.TrimSpace(tail))
	case "_files", "_directories", "_path_files":
		r.Positions = map[string]Argument{"*": r.argument(line)}
	case "compadd":
		if strings.TrimSpace(tail) == "-- *(N)" {
			r.Positions = map[string]Argument{"*": {Kind: "cwd"}}
			break
		}
		args, skipped := words(tail)
		if skipped != 0 || len(args) == 0 || args[0] != "--" {
			return r, "dynamic compadd"
		}
		for _, s := range args[1:] {
			if !literal.MatchString(s) {
				return r, "nonliteral compadd"
			}
		}
		if len(args) > 1 {
			r.Positions = map[string]Argument{"*": {Kind: "enum", Values: args[1:]}}
		}
	default:
		return r, "no direct declaration"
	}
	if len(r.Flags) > 0 {
		return r, ""
	}
	for _, a := range r.Positions {
		if useful(a) {
			return r, ""
		}
	}
	return r, "no supported candidates"
}

// Avoid combining conflicting flags from multiple branches. Only take the
// first command of a named, literal arm in a top-level service/variant case.
func extract(lines []string, source, name, variant string) (Rule, string) {
	// Common generated autoload wrapper with one declarative body.
	if len(lines) == 4 && lines[2] == "}" {
		if w := wrapper.FindStringSubmatch(lines[0]); w != nil && (lines[3] == w[1] || lines[3] == w[1]+" \"$@\"") {
			return one(lines[1], source)
		}
	}
	if len(lines) == 1 {
		return one(lines[0], source)
	}
	for i, line := range lines {
		switch line {
		case "case $service in", "case \"$service\" in", "case $variant in", "case \"$variant\" in":
			wanted := name
			if strings.Contains(line, "$variant") {
				if variant == "" {
					return Rule{}, "variant required"
				}
				wanted = variant
			}
			for j := i + 1; j < len(lines)-1; j++ {
				if lines[j] == "esac" || strings.HasPrefix(lines[j], "case ") {
					break
				}
				if m := branch.FindStringSubmatch(lines[j]); m != nil && m[1] == wanted {
					r, why := one(lines[j+1], source)
					r.Skipped++
					return r, why
				}
			}
			return Rule{}, "no direct literal arm"
		}
		if strings.HasPrefix(line, "local ") || strings.HasPrefix(line, "typeset ") {
			continue
		}
		if variant != "" && (strings.HasPrefix(line, "_pick_variant ") || strings.HasPrefix(line, "[[ $variant ")) {
			continue
		}
		return Rule{}, "control flow or runtime code"
	}
	return Rule{}, "no direct declaration"
}
func main() {
	src := flag.String("src", "", "Zsh completion directory")
	out := flag.String("out", "dist", "output directory")
	variants := flag.String("variant", "", "comma-separated command=variant selections")
	flag.Parse()
	if *src == "" {
		flag.Usage()
		os.Exit(2)
	}
	if e := compile(*src, *out, *variants); e != nil {
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}
func compile(src, out, selection string) error {
	variants := map[string]string{}
	if selection != "" {
		for _, pair := range strings.Split(selection, ",") {
			key, val, _ := strings.Cut(pair, "=")
			if !command.MatchString(key) || !command.MatchString(val) {
				return fmt.Errorf("invalid variant %q", pair)
			}
			variants[key] = val
		}
	}
	rules := map[string]Rule{}
	conflicts := map[string]bool{}
	rows := [][]string{{"file", "command", "variant", "status", "flags", "positions", "skips", "sha256", "mode"}}
	files := 0
	err := filepath.WalkDir(src, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || !d.Type().IsRegular() || (!strings.HasPrefix(d.Name(), "_") && !strings.HasSuffix(d.Name(), ".zsh")) {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		if info.Size() > 2<<20 {
			return fmt.Errorf("%s exceeds 2 MiB", path)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		text := strings.TrimPrefix(string(data), "\ufeff")
		header, _, _ := strings.Cut(text, "\n")
		if !strings.HasPrefix(header, "#compdef ") {
			return nil
		}
		if !utf8.ValidString(text) {
			return fmt.Errorf("invalid UTF-8 in %s", path)
		}
		files++
		rel, _ := filepath.Rel(src, path)
		rel = filepath.ToSlash(rel)
		lines := logical(text)
		hash := fmt.Sprintf("%x", sha256.Sum256(data))
		found := false
		for _, name := range commandNames(header) {
			if strings.HasPrefix(name, "#") || strings.HasPrefix(name, "-") {
				break
			}
			if !command.MatchString(name) {
				continue
			}
			found = true
			variant := variants[name]
			r, why := extract(lines, rel, name, variant)
			if why != "" {
				var extended Rule
				extended, why = lower(text, rel, name, variant)
				if why == "" {
					r = extended
				}
			}
			if why == "" && r.Mode == "" && len(lines) > 1 {
				resolveActions(&r, statements(text), nil)
			}
			if why == "" && r.Mode == "" {
				r.Mode = "direct"
			}
			if why == "" {
				key := strings.ToLower(name)
				if _, exists := rules[key]; exists {
					conflicts[key] = true
				}
				rules[key] = r
				why = "extracted"
			}
			rows = append(rows, []string{rel, name, variant, why, strconv.Itoa(len(r.Flags)), strconv.Itoa(len(r.Positions)), strconv.Itoa(r.Skipped), hash, r.Mode})
		}
		if !found {
			rows = append(rows, []string{rel, "", "", "no literal command", "0", "0", "0", hash, ""})
		}
		return nil
	})
	if err != nil {
		return err
	}
	for key := range conflicts {
		delete(rules, key)
	}
	for _, row := range rows[1:] {
		if conflicts[strings.ToLower(row[1])] {
			row[3] = "ambiguous command"
		}
	}
	if files == 0 {
		return fmt.Errorf("no #compdef declarations in %s", src)
	}
	if err = os.MkdirAll(out, 0755); err != nil {
		return err
	}
	f, err := os.Create(filepath.Join(out, "coverage.csv"))
	if err != nil {
		return err
	}
	w := csv.NewWriter(f)
	err = w.WriteAll(rows)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}

	data, err := json.Marshal(rules)
	if err != nil {
		return err
	}
	if err = os.WriteFile(filepath.Join(out, "rules.json"), data, 0644); err != nil {
		return err
	}
	fmt.Printf("%d #compdef files, %d command entries, %d bytes\n", files, len(rules), len(data))
	return nil
}
