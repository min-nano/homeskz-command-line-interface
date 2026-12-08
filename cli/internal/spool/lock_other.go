//go:build !windows

package spool

import (
	"errors"
	"os"
	"syscall"
)

// isLocked reports whether another process holds an exclusive flock on path.
// The real bridge runs only on Windows; this exists for tests and development
// (cli/internal/fakebridge takes the same flock).
func isLocked(path string) bool {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return false
	}
	defer f.Close()
	err = syscall.Flock(int(f.Fd()), syscall.LOCK_SH|syscall.LOCK_NB)
	if err == nil {
		_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
		return false
	}
	return errors.Is(err, syscall.EWOULDBLOCK)
}
