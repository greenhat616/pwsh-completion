// Package engine owns the indexes and short-lived results for one host identity.
package engine

import (
	"crypto/sha256"
	"encoding/json"
	"sync"
	"time"

	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/host"
)

const (
	ttl      = 1500 * time.Millisecond
	capacity = 128
	maxBytes = 256 << 10
)

type key = [sha256.Size]byte
type entry struct {
	result host.Result
	until  time.Time
}

type Engine struct {
	catalog *catalog
	backend host.Handler
	now     func() time.Time
	mu      sync.Mutex
	recent  map[key]entry
	pending map[key]chan struct{}
}

func New(dir string, backend host.Handler) *Engine {
	return &Engine{catalog: newCatalog(dir), backend: backend, now: time.Now, recent: make(map[key]entry), pending: make(map[key]chan struct{})}
}

func cacheable(r host.Result) bool {
	if r.Error != "" {
		return false
	}
	if len(r.Payload) != 0 {
		var meta struct {
			Values   []json.RawMessage
			Messages []json.RawMessage
		}
		return len(r.Payload) <= maxBytes && json.Unmarshal(r.Payload, &meta) == nil && len(meta.Values) > 0 && len(meta.Values) <= 500 && len(meta.Messages) == 0
	}
	if len(r.Values) == 0 || len(r.Values) > 500 {
		return false
	}
	n := 0
	for _, v := range r.Values {
		n += len(v.Value) + len(v.Description)
	}
	return n <= maxBytes
}

// Identical requests share one computation. Only a successful, bounded,
// non-empty result may be reused. A miss never blocks the other providers.
func (e *Engine) Complete(q host.Request) (host.Result, error) {
	if q.Provider == "index" {
		return e.catalog.lookup(q), nil
	}
	if q.Live || q.CWD == "" {
		return e.backend(q)
	}
	identity := q
	identity.ID = 0
	data, err := json.Marshal(identity)
	if err != nil {
		return host.Result{}, err
	}
	k := sha256.Sum256(data)
	for {
		e.mu.Lock()
		if v, ok := e.recent[k]; ok && e.now().Before(v.until) {
			e.mu.Unlock()
			result := v.result
			result.Cached = true
			result.ZLEMicros = 0
			return result, nil
		}
		if wait := e.pending[k]; wait != nil {
			e.mu.Unlock()
			<-wait
			continue
		}
		e.pending[k] = make(chan struct{})
		e.mu.Unlock()
		break
	}
	result, err := e.backend(q)
	save := err == nil && cacheable(result)
	e.mu.Lock()
	if save {
		now := e.now()
		for id, v := range e.recent {
			if !now.Before(v.until) {
				delete(e.recent, id)
			}
		}
		if len(e.recent) >= capacity {
			var oldest key
			var deadline time.Time
			for id, v := range e.recent {
				if deadline.IsZero() || v.until.Before(deadline) {
					oldest, deadline = id, v.until
				}
			}
			delete(e.recent, oldest)
		}
		e.recent[k] = entry{result, now.Add(ttl)}
	}
	close(e.pending[k])
	delete(e.pending, k)
	e.mu.Unlock()
	return result, err
}
