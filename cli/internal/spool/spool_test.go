package spool

import (
	"os"
	"path/filepath"
	"sort"
	"testing"
)

func TestNewIDIsValidAndOrdered(t *testing.T) {
	ids := make([]string, 50)
	for i := range ids {
		ids[i] = NewID()
		if !ValidID(ids[i]) {
			t.Fatalf("invalid id %q", ids[i])
		}
	}
	if !sort.StringsAreSorted(ids) {
		t.Fatalf("ids are not in creation order: %v", ids)
	}
	for _, bad := range []string{"", "../x", "a.b", "a b"} {
		if ValidID(bad) {
			t.Errorf("accepted %q", bad)
		}
	}
}

func TestReadResponse(t *testing.T) {
	dir := t.TempDir()
	cases := map[string]bool{
		"\xEF\xBB\xBF{\"ok\":true,\"result\":{}}": true,
		`{"ok":true}`: true,
		`{"ok":false,"error":{"code":"x","message":"y"}}`: true,
		`{"ok":false}`: false,
		`{"ok":tru`:    false,
	}
	for body, valid := range cases {
		p := filepath.Join(dir, "r.res.json")
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		_, err := readResponse(p)
		if (err == nil) != valid {
			t.Errorf("%q: err=%v", body, err)
		}
	}
}

func TestNotRunningWithoutLock(t *testing.T) {
	dir := t.TempDir()
	if Running(dir) {
		t.Fatal("running without lock file")
	}
	if err := os.WriteFile(filepath.Join(dir, LockName), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if Running(dir) {
		t.Fatal("running with an unheld lock file")
	}
}
