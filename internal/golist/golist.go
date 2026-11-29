// Package golist runs the go command to find a module and list its packages.
package golist

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// Package mirrors the subset of `go list -json` output wayfinder reads.
type Package struct {
	ImportPath string
	Name       string
	Doc        string // the synopsis of the package's doc comment
	Dir        string
	GoFiles    []string
	Imports    []string
	Module     *Module
	Error      *struct {
		Err string
	}
}

// Module is the module a listed package belongs to.
type Module struct {
	Path string
	Main bool
}

// ModuleRoot returns the root directory of the module that contains dir, so
// every view covers the whole module whichever directory it starts from.
func ModuleRoot(ctx context.Context, dir string) (string, error) {
	out, err := run(ctx, dir, "env", "GOMOD")
	if err != nil {
		return "", err
	}

	gomod := strings.TrimSpace(string(out))
	if gomod == "" || gomod == os.DevNull {
		return "", fmt.Errorf("%s is not inside a Go module", dir)
	}

	return filepath.Dir(gomod), nil
}

// List lists every package under dir; with deps, also everything they
// depend on, in other modules and the standard library.
func List(ctx context.Context, dir string, deps bool) ([]Package, error) {
	// -e keeps going past packages that fail to load, so one broken package
	// still shows up (with its error) instead of hiding the whole module.
	args := []string{"list", "-e", "-json"}
	if deps {
		args = append(args, "-deps")
	}

	out, err := run(ctx, dir, append(args, "./...")...)
	if err != nil {
		return nil, err
	}

	return Decode(bytes.NewReader(out))
}

// Decode reads the stream of concatenated JSON objects `go list -json`
// prints; it is not a JSON array, so it needs a Decoder loop.
func Decode(r io.Reader) ([]Package, error) {
	dec := json.NewDecoder(r)
	var pkgs []Package
	for {
		var p Package
		err := dec.Decode(&p)
		if errors.Is(err, io.EOF) {
			return pkgs, nil
		}

		if err != nil {
			return nil, fmt.Errorf("decode go list output: %w", err)
		}

		pkgs = append(pkgs, p)
	}
}

func run(ctx context.Context, dir string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "go", args...)
	cmd.Dir = dir
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("go %s: %w: %s", args[0], err, bytes.TrimSpace(stderr.Bytes()))
	}

	return out, nil
}
