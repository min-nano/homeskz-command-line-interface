// Package fakebridge is an in-process stand-in for bridge/HkzBridge.psm1, used
// by the CLI tests. It follows docs/protocol.md the same way the real bridge does.
package fakebridge

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

// Handler answers one request. It returns the whole response object.
type Handler func(tool string, args json.RawMessage) map[string]any

// Bridge serves a spool directory until Stop is called.
type Bridge struct {
	dir     string
	handler Handler
	lock    *os.File
	stop    chan struct{}
	done    sync.WaitGroup
	// Hold, when set, makes the bridge leave requests unclaimed.
	mu   sync.Mutex
	hold bool
}

// Start takes the lock in dir and serves requests with h.
func Start(t testing.TB, dir string, h Handler) *Bridge {
	t.Helper()
	lock, err := takeLock(filepath.Join(dir, "bridge.lock"))
	if err != nil {
		t.Fatalf("fakebridge: lock: %v", err)
	}
	b := &Bridge{dir: dir, handler: h, lock: lock, stop: make(chan struct{})}
	b.done.Add(1)
	go b.loop()
	t.Cleanup(b.Stop)
	return b
}

// SetHold makes the bridge stop claiming requests (true) or resume (false).
func (b *Bridge) SetHold(v bool) {
	b.mu.Lock()
	b.hold = v
	b.mu.Unlock()
}

// Stop ends serving and releases the lock. It may be called more than once.
func (b *Bridge) Stop() {
	select {
	case <-b.stop:
		return
	default:
	}
	close(b.stop)
	b.done.Wait()
	releaseLock(b.lock)
}

func (b *Bridge) held() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.hold
}

func (b *Bridge) loop() {
	defer b.done.Done()
	tick := time.NewTicker(10 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-b.stop:
			return
		case <-tick.C:
		}
		if b.held() {
			continue
		}
		names, _ := filepath.Glob(filepath.Join(b.dir, "*.req.json"))
		sort.Strings(names)
		for _, req := range names {
			b.serve(req)
		}
	}
}

func (b *Bridge) serve(req string) {
	id := strings.TrimSuffix(filepath.Base(req), ".req.json")
	run := filepath.Join(b.dir, id+".run")
	if err := os.Rename(req, run); err != nil {
		return
	}
	defer os.Remove(run)
	var body struct {
		Tool string          `json:"tool"`
		Args json.RawMessage `json:"args"`
	}
	raw, err := os.ReadFile(run)
	var resp map[string]any
	if err == nil {
		err = json.Unmarshal(raw, &body)
	}
	if err != nil {
		resp = map[string]any{"ok": false, "error": map[string]any{"code": "bad_request", "message": err.Error()}}
	} else {
		resp = b.handler(body.Tool, body.Args)
	}
	out, _ := json.Marshal(resp)
	tmp := filepath.Join(b.dir, id+".res.tmp")
	if err := os.WriteFile(tmp, out, 0o600); err != nil {
		return
	}
	_ = os.Rename(tmp, filepath.Join(b.dir, id+".res.json"))
}
