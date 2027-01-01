//go:build linux || windows || darwin

package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// installBinary copies the running executable to dst (unless it already
// runs from there), so the service doesn't depend on wherever it was
// launched from, like an AppImage mount that disappears.
func installBinary(dst string) (string, error) {
	src, err := os.Executable()
	if err != nil {
		return "", err
	}
	if src, err = filepath.EvalSymlinks(src); err != nil {
		return "", err
	}
	if abs, _ := filepath.Abs(dst); abs == src {
		return src, nil
	}
	if err := copyFile(src, dst, 0o755); err != nil {
		return "", fmt.Errorf("install %s: %w", dst, err)
	}
	return dst, nil
}

func copyFile(src, dst string, mode os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	tmp := dst + ".new"
	out, err := os.OpenFile(tmp, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	if err := out.Close(); err != nil {
		return err
	}
	return replaceFile(tmp, dst)
}
