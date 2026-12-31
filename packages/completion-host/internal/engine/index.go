package engine

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/host"
)

type ranked struct {
	host.Candidate
	rank int
}

type group []ranked

// Keep the generator's ranking, even though prefix lookup uses sorted keys.
func (g *group) UnmarshalJSON(data []byte) error {
	d := json.NewDecoder(bytes.NewReader(data))
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return errors.New("expected option map")
	}
	var list group
	for d.More() {
		k, err := d.Token()
		if err != nil {
			return err
		}
		var tip string
		if err := d.Decode(&tip); err != nil {
			return err
		}
		name := k.(string)
		if name == "" || strings.IndexFunc(name, unicode.IsControl) >= 0 {
			continue
		}
		list = append(list, ranked{host.Candidate{Value: name, Description: tip}, len(list)})
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Value < list[j].Value })
	*g = list
	return nil
}

func (g group) match(prefix, head string) []host.Candidate {
	start := sort.Search(len(g), func(i int) bool { return g[i].Value >= prefix })
	end := start
	for end < len(g) && strings.HasPrefix(g[end].Value, prefix) {
		end++
	}
	matched := append(group(nil), g[start:end]...)
	sort.Slice(matched, func(i, j int) bool { return matched[i].rank < matched[j].rank })
	out := make([]host.Candidate, len(matched))
	for i, m := range matched {
		out[i] = m.Candidate
		out[i].Value = head + m.Value
	}
	return out
}

type snapshot struct {
	Name          string
	Stamp, Length int64
	Groups        map[string]group
}

type loaded struct {
	modified   time.Time
	size       int64
	index      snapshot
	generation uint64
}
type catalog struct {
	mu     sync.Mutex
	dir    string
	files  map[string]loaded
	serial uint64
}

func newCatalog(dir string) *catalog {
	return &catalog{dir: dir, files: make(map[string]loaded)}
}

func readIndex(path string, static bool) (snapshot, error) {
	var s snapshot
	f, err := os.Open(path)
	if err != nil {
		return s, err
	}
	defer f.Close()
	const limit = 8 << 20
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || len(b) > limit {
		return s, errors.New("unreadable or oversized index")
	}
	b = bytes.TrimPrefix(b, []byte{0xef, 0xbb, 0xbf})
	if name := filepath.Base(path); strings.HasPrefix(name, "psc-") {
		return compilePSC(strings.TrimSuffix(strings.TrimPrefix(name, "psc-"), ".json"), b)
	}
	if static {
		err = json.Unmarshal(b, &s.Groups)
	} else {
		err = json.Unmarshal(b, &s)
	}
	return s, err
}

// The client selects a provider, never a file path. A corrupt, missing or
// stale snapshot must fall through to the live provider.
func (c *catalog) load(file string) loaded {
	c.mu.Lock()
	defer c.mu.Unlock()
	path := filepath.Join(c.dir, file)
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() {
		delete(c.files, file)
		return loaded{}
	}
	if prev, ok := c.files[file]; ok && prev.modified.Equal(info.ModTime()) && prev.size == info.Size() {
		return prev
	}
	s, err := readIndex(path, file == "static.json")
	if err != nil {
		s = snapshot{}
	}
	c.serial++
	v := loaded{info.ModTime(), info.Size(), s, c.serial}
	c.files[file] = v
	return v
}

func (c *catalog) lookup(q host.Request) host.Result {
	miss := host.Result{Source: "miss", Values: []host.Candidate{}}
	if len(q.Args) < 2 {
		return miss
	}
	cmd := q.Args[0]
	file := "static.json"
	switch q.Bridge {
	case "":
	case "psc":
		if strings.ContainsAny(cmd, `/\:`) {
			return miss
		}
		file = "psc-" + cmd + ".json"
	case "cobra", "zsh":
		if strings.ContainsAny(cmd, `/\:`) || q.Stamp <= 0 || q.Length <= 0 {
			return miss
		}
		file = q.Bridge + "-" + cmd + ".json"
	default:
		return miss
	}
	before := q.Args[:len(q.Args)-1]
	for _, w := range before {
		if w == "" || strings.IndexFunc(w, unicode.IsSpace) >= 0 {
			return miss
		}
	}
	line := strings.Join(before, " ") + " "
	word := q.Args[len(q.Args)-1]
	head := ""
	if strings.HasPrefix(word, "--") {
		if option, value, ok := strings.Cut(word, "="); ok {
			line += option + " "
			head = option + "="
			word = value
		} else {
			line += "--"
		}
	} else if strings.HasPrefix(word, "-") {
		if q.Bridge != "psc" {
			return miss
		}
		line += "-"
	}
	v := c.load(file)
	s := v.index
	if q.Bridge != "" && q.Bridge != "psc" && (s.Name != cmd || s.Stamp != q.Stamp || s.Length != q.Length) {
		return miss
	}
	miss.Groups = len(s.Groups)
	miss.Generation = v.generation
	if g := s.Groups[line]; len(g) > 0 {
		miss.Values = g.match(word, head)
		if len(miss.Values) > 0 {
			miss.Source = "static"
			if q.Bridge != "" {
				miss.Source = q.Bridge + "-index"
			}
		}
	}
	return miss
}
