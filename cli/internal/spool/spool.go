// Package spool implements the caller side of the spool protocol (docs/protocol.md).
//
// The caller places one request file in the spool directory and waits for the
// bridge (bridge/HkzBridge.psm1, running in the interactive Windows session that
// also runs HomesKZ2) to write the matching response file.
package spool

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sync/atomic"
	"time"
)

// Protocol is the protocol version written into every request.
const Protocol = 0

// File names inside the spool directory (docs/protocol.md "Files").
const (
	LockName   = "bridge.lock"
	reqSuffix  = ".req.json"
	resSuffix  = ".res.json"
	tmpSuffix  = ".tmp"
	pollPeriod = 50 * time.Millisecond
)

var idPattern = regexp.MustCompile(`^[0-9A-Za-z_-]{1,64}$`)

// Errors returned by Call. The CLI maps each one to its own exit status.
var (
	// ErrDown means no bridge holds the lock. The request was not placed.
	ErrDown = errors.New("bridge is not running")
	// ErrTimeout means the request was withdrawn before the bridge claimed it,
	// so it was not executed.
	ErrTimeout = errors.New("timed out before the bridge picked up the request")
	// ErrNoResponse means the bridge claimed the request but did not answer in
	// time. The tool may or may not have run.
	ErrNoResponse = errors.New("timed out after the bridge picked up the request")
)

// Request is the body of <id>.req.json.
type Request struct {
	Protocol int             `json:"protocol"`
	Tool     string          `json:"tool"`
	Args     json.RawMessage `json:"args"`
}

// ToolError is the error object of a failed response.
type ToolError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *ToolError) Error() string { return e.Code + ": " + e.Message }

// Response is the body of <id>.res.json.
type Response struct {
	OK     bool            `json:"ok"`
	Result json.RawMessage `json:"result,omitempty"`
	Error  *ToolError      `json:"error,omitempty"`
}

// DefaultDir returns the spool directory used when none is given:
// %LOCALAPPDATA%\hkz-cli\spool on Windows (the same default as the bridge),
// and the user cache directory elsewhere (used only by tests and development).
func DefaultDir() (string, error) {
	if base := os.Getenv("LOCALAPPDATA"); base != "" {
		return filepath.Join(base, "hkz-cli", "spool"), nil
	}
	base, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(base, "hkz-cli", "spool"), nil
}

// Running reports whether a bridge currently holds the lock in dir.
func Running(dir string) bool {
	return isLocked(filepath.Join(dir, LockName))
}

var lastStamp atomic.Int64

// NewID returns an id whose lexical order follows the creation order within
// this process. The clock is coarse on Windows, so equal readings are bumped
// by one nanosecond.
func NewID() string {
	now := time.Now().UnixNano()
	for {
		last := lastStamp.Load()
		if now <= last {
			now = last + 1
		}
		if lastStamp.CompareAndSwap(last, now) {
			break
		}
	}
	var b [4]byte
	_, _ = rand.Read(b[:])
	return fmt.Sprintf("%019d-%s", now, hex.EncodeToString(b[:]))
}

// ValidID reports whether id may be used as a file name in the spool.
func ValidID(id string) bool { return idPattern.MatchString(id) }

// Call places one request and waits up to timeout for its response.
func Call(dir, tool string, args json.RawMessage, timeout time.Duration) (*Response, error) {
	if !Running(dir) {
		return nil, ErrDown
	}
	if len(args) == 0 {
		args = json.RawMessage("{}")
	}
	body, err := json.Marshal(Request{Protocol: Protocol, Tool: tool, Args: args})
	if err != nil {
		return nil, err
	}
	id := NewID()
	req := filepath.Join(dir, id+reqSuffix)
	res := filepath.Join(dir, id+resSuffix)
	if err := publish(filepath.Join(dir, id+".req"+tmpSuffix), req, body); err != nil {
		return nil, err
	}

	deadline := time.Now().Add(timeout)
	for {
		if resp, err := readResponse(res); err == nil {
			_ = os.Remove(res)
			return resp, nil
		} else if !errors.Is(err, fs.ErrNotExist) {
			_ = os.Remove(res)
			return nil, err
		}
		if time.Now().After(deadline) {
			// Withdraw the request. If it is still there, the bridge never saw it.
			if err := os.Remove(req); err == nil {
				return nil, ErrTimeout
			}
			return nil, ErrNoResponse
		}
		time.Sleep(pollPeriod)
	}
}

// publish writes body to tmp and renames it to name, so that readers never see
// a partly written file.
func publish(tmp, name string, body []byte) error {
	_ = os.Remove(tmp)
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	if _, err := f.Write(body); err != nil {
		f.Close()
		_ = os.Remove(tmp)
		return err
	}
	if err := f.Close(); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, name); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

func readResponse(path string) (*Response, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		// Not there yet, or (Windows) still being renamed by the bridge: read again later.
		return nil, fs.ErrNotExist
	}
	// PowerShell 5.1 may write a UTF-8 BOM.
	if len(b) >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF {
		b = b[3:]
	}
	var resp Response
	if err := json.Unmarshal(b, &resp); err != nil {
		return nil, fmt.Errorf("malformed response %s: %w", filepath.Base(path), err)
	}
	if !resp.OK && resp.Error == nil {
		return nil, fmt.Errorf("malformed response %s: ok is false without error", filepath.Base(path))
	}
	if resp.OK && len(resp.Result) == 0 {
		resp.Result = json.RawMessage("null")
	}
	return &resp, nil
}
