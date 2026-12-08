//go:build windows

package fakebridge

import (
	"os"
	"syscall"
)

// takeLock opens path without sharing, as the real bridge does (FileShare.None).
func takeLock(path string) (*os.File, error) {
	p, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	h, err := syscall.CreateFile(p, syscall.GENERIC_READ|syscall.GENERIC_WRITE, 0, nil,
		syscall.OPEN_ALWAYS, syscall.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, err
	}
	return os.NewFile(uintptr(h), path), nil
}

func releaseLock(f *os.File) { _ = f.Close() }
