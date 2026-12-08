package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/min-nano/homeskz-command-line-interface/cli/internal/fakebridge"
)

type result struct {
	code           int
	stdout, stderr string
}

func invoke(t *testing.T, stdin string, vars map[string]string, args ...string) result {
	t.Helper()
	var out, errOut bytes.Buffer
	e := env{
		stdin:  strings.NewReader(stdin),
		stdout: &out,
		stderr: &errOut,
		getenv: func(k string) string { return vars[k] },
	}
	code := run(args, e)
	return result{code, out.String(), errOut.String()}
}

// handler mimics the tool table of bridge/HkzBridge.psm1.
func handler(tool string, args json.RawMessage) map[string]any {
	switch tool {
	case "ping":
		return map[string]any{"ok": true, "result": map[string]any{"pong": true}}
	case "tools":
		return map[string]any{"ok": true, "result": map[string]any{"tools": []any{}}}
	case "echo":
		var v any
		_ = json.Unmarshal(args, &v)
		return map[string]any{"ok": true, "result": v}
	case "calc.run":
		return map[string]any{"ok": false, "error": map[string]any{"code": "not_implemented", "message": "TODO"}}
	case "bad":
		return map[string]any{"ok": false, "error": map[string]any{"code": "invalid_args", "message": "path is required"}}
	case "boom":
		return map[string]any{"ok": false, "error": map[string]any{"code": "tool_failed", "message": "window not found"}}
	}
	return map[string]any{"ok": false, "error": map[string]any{"code": "unknown_tool", "message": tool}}
}

func spoolVars(dir string) map[string]string { return map[string]string{"HKZ_SPOOL": dir} }

func TestStatus(t *testing.T) {
	dir := t.TempDir()
	r := invoke(t, "", spoolVars(dir), "status")
	if r.code != exitDown || !strings.Contains(r.stdout, `"running":false`) {
		t.Fatalf("down: %+v", r)
	}
	fakebridge.Start(t, dir, handler)
	r = invoke(t, "", spoolVars(dir), "status")
	if r.code != exitOK || !strings.Contains(r.stdout, `"running":true`) {
		t.Fatalf("running: %+v", r)
	}
}

func TestCallWhenDownPlacesNothing(t *testing.T) {
	dir := t.TempDir()
	r := invoke(t, "", spoolVars(dir), "call", "ping")
	if r.code != exitDown || r.stdout != "" {
		t.Fatalf("%+v", r)
	}
	if names, _ := filepath.Glob(filepath.Join(dir, "*.req.json")); len(names) != 0 {
		t.Fatalf("request left behind: %v", names)
	}
}

func TestCallResults(t *testing.T) {
	dir := t.TempDir()
	fakebridge.Start(t, dir, handler)
	cases := []struct {
		name  string
		stdin string
		args  []string
		code  int
		out   string
		err   string
	}{
		{"ping", "", []string{"call", "ping"}, exitOK, `{"pong":true}` + "\n", ""},
		{"tools", "", []string{"tools"}, exitOK, `{"tools":[]}` + "\n", ""},
		{"args", "", []string{"call", "echo", `{ "a" : 1 }`}, exitOK, `{"a":1}` + "\n", ""},
		{"stdin with BOM", "\xEF\xBB\xBF{\"b\":2}\r\n", []string{"call", "echo", "-"}, exitOK, `{"b":2}` + "\n", ""},
		{"flags after", "", []string{"call", "ping", "--timeout", "5s"}, exitOK, `{"pong":true}` + "\n", ""},
		{"not implemented", "", []string{"call", "calc.run"}, exitNotImplemented, "", "not_implemented"},
		{"invalid args", "", []string{"call", "bad"}, exitInvalidArgs, "", "invalid_args"},
		{"tool failed", "", []string{"call", "boom"}, exitToolFailed, "", "tool_failed"},
		{"unknown", "", []string{"call", "nope"}, exitUnknownTool, "", "unknown_tool"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			r := invoke(t, c.stdin, spoolVars(dir), c.args...)
			if r.code != c.code || r.stdout != c.out || !strings.Contains(r.stderr, c.err) {
				t.Fatalf("got %+v", r)
			}
		})
	}
	// The caller removes its response; nothing but the lock stays in the spool.
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		if e.Name() != "bridge.lock" {
			t.Errorf("left in spool: %s", e.Name())
		}
	}
}

func TestTimeoutWithdrawsUnclaimedRequest(t *testing.T) {
	dir := t.TempDir()
	b := fakebridge.Start(t, dir, handler)
	b.SetHold(true)
	r := invoke(t, "", spoolVars(dir), "call", "ping", "--timeout", "200ms")
	if r.code != exitTimeout {
		t.Fatalf("%+v", r)
	}
	if names, _ := filepath.Glob(filepath.Join(dir, "*.req.json")); len(names) != 0 {
		t.Fatalf("request not withdrawn: %v", names)
	}
}

func TestTimeoutAfterClaim(t *testing.T) {
	dir := t.TempDir()
	slow := func(tool string, args json.RawMessage) map[string]any {
		time.Sleep(500 * time.Millisecond)
		return handler(tool, args)
	}
	fakebridge.Start(t, dir, slow)
	r := invoke(t, "", spoolVars(dir), "call", "ping", "--timeout=150ms")
	if r.code != exitNoResponse {
		t.Fatalf("%+v", r)
	}
}

func TestUsage(t *testing.T) {
	dir := t.TempDir()
	for _, args := range [][]string{
		{},
		{"frobnicate"},
		{"call"},
		{"call", "ping", "[1]"},
		{"call", "ping", "not json"},
		{"status", "extra"},
		{"--timeout", "soon", "status"},
		{"--bogus", "status"},
		{"--spool"},
	} {
		r := invoke(t, "", spoolVars(dir), args...)
		if r.code != exitUsage {
			t.Errorf("%q: %+v", args, r)
		}
	}
	if r := invoke(t, "", nil, "--help"); r.code != exitOK || !strings.Contains(r.stdout, "Exit status") {
		t.Errorf("help: %+v", r)
	}
}

func TestEnvAndFlagPrecedence(t *testing.T) {
	dir := t.TempDir()
	other := t.TempDir()
	vars := map[string]string{"HKZ_SPOOL": other, "HKZ_TIMEOUT": "nonsense"}
	// The flag wins over both variables, so the invalid HKZ_TIMEOUT is never read.
	r := invoke(t, "", vars, "status", "--spool", dir, "--timeout", "1s")
	if r.code != exitDown || !strings.Contains(r.stdout, jsonString(dir)) {
		t.Fatalf("%+v", r)
	}
	if r := invoke(t, "", vars, "status"); r.code != exitUsage {
		t.Fatalf("invalid HKZ_TIMEOUT accepted: %+v", r)
	}
}

func TestVersion(t *testing.T) {
	r := invoke(t, "", nil, "version")
	if r.code != exitOK || !strings.Contains(r.stdout, `"version":"dev"`) {
		t.Fatalf("%+v", r)
	}
}

func jsonString(s string) string {
	b, _ := json.Marshal(s)
	return string(b)
}
