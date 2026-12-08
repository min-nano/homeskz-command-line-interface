// Command hkz drives Integral's HomesKZ (ホームズ君構造EX) through the bridge
// that runs in the same Windows session (bridge/HkzBridge.psm1).
//
// The usage text below is the single source of truth for commands, flags,
// output and exit statuses (CLAUDE.md).
package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"time"

	"github.com/min-nano/homeskz-command-line-interface/cli/internal/spool"
)

// version is set at build time with -ldflags "-X main.version=<tag>".
var version = "dev"

// Exit statuses. Keep in sync with usage below and docs/protocol.md "Error codes".
const (
	exitOK             = 0
	exitFailure        = 1
	exitUsage          = 2
	exitTimeout        = 3
	exitNoResponse     = 4
	exitDown           = 5
	exitToolFailed     = 21
	exitInvalidArgs    = 22
	exitUnknownTool    = 23
	exitNotImplemented = 24
)

const defaultTimeout = 60 * time.Second

const usage = `hkz - command line interface for HomesKZ (unofficial)

Usage:
  hkz status                 Report whether the bridge is running.
  hkz tools                  List the tools the bridge offers.
  hkz call <tool> [<json>]   Call one tool. <json> is an object of arguments;
                             pass - to read it from standard input.
  hkz version                Print the version of this command.
  hkz help                   Print this text.

Flags (may be given anywhere; the environment variable is used when the flag is absent):
  --spool <dir>       Spool directory shared with the bridge.          HKZ_SPOOL
                      Default: %LOCALAPPDATA%\hkz-cli\spool
  --timeout <dur>     How long to wait for a response (Go duration,    HKZ_TIMEOUT
                      e.g. 30s, 5m). Default: 60s

Output:
  On success the result is printed to standard output as one line of JSON.
  On failure nothing is printed to standard output, and one line of JSON
  {"error":{"code":"...","message":"..."}} is printed to standard error.

Exit status:
   0  success
   1  other failure (spool not writable, malformed response, ...)
   2  usage error
   3  timed out before the bridge picked up the request (not executed)
   4  timed out after the bridge picked up the request (may have been executed)
   5  the bridge is not running (status prints {"running":false,...} and exits 5)
  21  the tool failed                      (error code tool_failed or others)
  22  the arguments were rejected          (error code invalid_args)
  23  no such tool                         (error code unknown_tool)
  24  the tool is not implemented yet      (error code not_implemented)

hkz is primitive: it does one thing once. It does not retry, and it does not
start the bridge or HomesKZ. Callers combine commands as needed.
`

type env struct {
	stdin          io.Reader
	stdout, stderr io.Writer
	getenv         func(string) string
}

func main() {
	os.Exit(run(os.Args[1:], env{os.Stdin, os.Stdout, os.Stderr, os.Getenv}))
}

type options struct {
	spool   string
	timeout time.Duration
	help    bool
	args    []string
}

func parse(argv []string, e env) (*options, error) {
	o := &options{}
	var spoolSet, timeoutSet bool
	var timeoutText string
	for i := 0; i < len(argv); i++ {
		a := argv[i]
		name, value, hasValue := strings.Cut(a, "=")
		switch name {
		case "-h", "--help":
			o.help = true
			continue
		case "--spool", "--timeout":
			if !hasValue {
				if i+1 >= len(argv) {
					return nil, fmt.Errorf("%s needs a value", name)
				}
				i++
				value = argv[i]
			}
			if name == "--spool" {
				o.spool, spoolSet = value, true
			} else {
				timeoutText, timeoutSet = value, true
			}
			continue
		case "--":
			o.args = append(o.args, argv[i+1:]...)
			return o.finish(e, spoolSet, timeoutSet, timeoutText)
		}
		if strings.HasPrefix(a, "-") && a != "-" {
			return nil, fmt.Errorf("unknown flag %s", a)
		}
		o.args = append(o.args, a)
	}
	return o.finish(e, spoolSet, timeoutSet, timeoutText)
}

func (o *options) finish(e env, spoolSet, timeoutSet bool, timeoutText string) (*options, error) {
	if !spoolSet {
		o.spool = e.getenv("HKZ_SPOOL")
	}
	if o.spool == "" {
		d, err := spool.DefaultDir()
		if err != nil {
			return nil, err
		}
		o.spool = d
	}
	if !timeoutSet {
		timeoutText = e.getenv("HKZ_TIMEOUT")
	}
	o.timeout = defaultTimeout
	if timeoutText != "" {
		d, err := time.ParseDuration(timeoutText)
		if err != nil || d <= 0 {
			return nil, fmt.Errorf("invalid timeout %q", timeoutText)
		}
		o.timeout = d
	}
	return o, nil
}

func run(argv []string, e env) int {
	o, err := parse(argv, e)
	if err != nil {
		return fail(e, exitUsage, "usage", err.Error())
	}
	if o.help || len(o.args) == 0 {
		fmt.Fprint(e.stdout, usage)
		if o.help {
			return exitOK
		}
		return exitUsage
	}
	cmd, rest := o.args[0], o.args[1:]
	switch cmd {
	case "help":
		fmt.Fprint(e.stdout, usage)
		return exitOK
	case "version":
		if len(rest) != 0 {
			return fail(e, exitUsage, "usage", "version takes no arguments")
		}
		return emit(e, map[string]any{"version": version, "protocol": spool.Protocol})
	case "status":
		if len(rest) != 0 {
			return fail(e, exitUsage, "usage", "status takes no arguments")
		}
		running := spool.Running(o.spool)
		emit(e, map[string]any{"running": running, "spool": o.spool})
		if !running {
			return exitDown
		}
		return exitOK
	case "tools":
		if len(rest) != 0 {
			return fail(e, exitUsage, "usage", "tools takes no arguments")
		}
		return call(e, o, "tools", nil)
	case "call":
		if len(rest) < 1 || len(rest) > 2 {
			return fail(e, exitUsage, "usage", "call takes <tool> and an optional <json>")
		}
		var args json.RawMessage
		if len(rest) == 2 {
			text := []byte(rest[1])
			if rest[1] == "-" {
				text, err = io.ReadAll(e.stdin)
				if err != nil {
					return fail(e, exitFailure, "stdin", err.Error())
				}
				// PowerShell 5.1 pipes may start with a UTF-8 BOM.
				text = bytes.TrimPrefix(text, []byte("\xEF\xBB\xBF"))
			}
			var obj map[string]json.RawMessage
			if err := json.Unmarshal(text, &obj); err != nil || obj == nil {
				return fail(e, exitUsage, "usage", "arguments must be a JSON object")
			}
			args = json.RawMessage(bytes.TrimSpace(text))
		}
		return call(e, o, rest[0], args)
	default:
		return fail(e, exitUsage, "usage", fmt.Sprintf("unknown command %q (see hkz help)", cmd))
	}
}

func call(e env, o *options, tool string, args json.RawMessage) int {
	resp, err := spool.Call(o.spool, tool, args, o.timeout)
	switch {
	case errors.Is(err, spool.ErrDown):
		return fail(e, exitDown, "down", "the bridge is not running (spool: "+o.spool+")")
	case errors.Is(err, spool.ErrTimeout):
		return fail(e, exitTimeout, "timeout", err.Error())
	case errors.Is(err, spool.ErrNoResponse):
		return fail(e, exitNoResponse, "no_response", err.Error())
	case err != nil:
		return fail(e, exitFailure, "failure", err.Error())
	}
	if resp.OK {
		var buf bytes.Buffer
		if err := json.Compact(&buf, resp.Result); err != nil {
			return fail(e, exitFailure, "failure", "malformed result: "+err.Error())
		}
		fmt.Fprintln(e.stdout, buf.String())
		return exitOK
	}
	return fail(e, exitForCode(resp.Error.Code), resp.Error.Code, resp.Error.Message)
}

func exitForCode(code string) int {
	switch code {
	case "invalid_args":
		return exitInvalidArgs
	case "unknown_tool":
		return exitUnknownTool
	case "not_implemented":
		return exitNotImplemented
	default:
		return exitToolFailed
	}
}

func emit(e env, v any) int {
	b, err := json.Marshal(v)
	if err != nil {
		return fail(e, exitFailure, "failure", err.Error())
	}
	fmt.Fprintln(e.stdout, string(b))
	return exitOK
}

func fail(e env, status int, code, message string) int {
	b, _ := json.Marshal(map[string]any{"error": map[string]string{"code": code, "message": message}})
	fmt.Fprintln(e.stderr, string(b))
	return status
}
