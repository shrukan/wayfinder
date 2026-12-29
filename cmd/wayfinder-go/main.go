// Command wayfinder-go analyzes a Go module and prints JSON for editor viewers.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"

	"github.com/shrukan/wayfinder/internal/cmds"
	"github.com/shrukan/wayfinder/internal/funcs"
	"github.com/shrukan/wayfinder/internal/impact"
	"github.com/shrukan/wayfinder/internal/modview"
	"github.com/shrukan/wayfinder/internal/pkggraph"
	"github.com/shrukan/wayfinder/internal/pkgview"
)

// version is this release; protocol is the shape of what the commands
// print, which the Neovim plugin checks before it reads any of it. Bump
// protocol with every change the plugin has to know about.
const (
	version  = "0.2.0" // x-release-please-version
	protocol = 3
)

const usage = `usage: wayfinder-go <command> [flags]

commands:
  module  the module as a tree: its packages by directory and, where it
          has a CLI, its commands; both filled in when opened
  cmds    print the module's CLI command tree (urfave/cli, cobra) as JSON
  func    describe the functions declared at file:line…: signature and the
          objects each works with, as JSON
  pkg     describe one package as a tree: its API grouped as godoc groups
          it, struct fields, how much the module uses each part, imports
          and importers (argument: import path or directory; default: the
          package in -C dir)
  pkgs    print the module's package import graph as JSON
  impact  what the changes since the default branch (or [ref]) touch:
          the functions changed, what reaches them, the commands and
          tests that do, and the changed functions no test reaches
  tests   the tests that reach what changed since the default branch (or
          [ref]), the changed functions none reaches, and the go test
          command for them; --run runs them, adds how each went, and exits
          with 1 when one fails
  version print the version and the protocol the plugin checks

Every command takes -C dir: any directory inside the module (default ".").
`

func main() {
	if len(os.Args) < 2 {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()

	var err error
	switch os.Args[1] {
	case "module":
		err = run(os.Args[2:], "module", func(dir string) (any, error) { return modview.Load(ctx, dir) })
	case "cmds":
		err = run(os.Args[2:], "cmds", func(dir string) (any, error) { return cmds.Load(ctx, dir) })
	case "func":
		err = runFunc(ctx, os.Args[2:])
	case "pkg":
		err = runPkg(ctx, os.Args[2:])
	case "impact":
		err = runImpact(ctx, os.Args[2:])
	case "tests":
		err = runTests(ctx, os.Args[2:])
	case "pkgs":
		err = run(os.Args[2:], "pkgs", func(dir string) (any, error) { return pkggraph.Load(ctx, dir) })
	case "version", "--version":
		fmt.Printf("wayfinder-go %s (protocol %d)\n", version, protocol)
		return
	case "-h", "--help", "help":
		fmt.Print(usage)
		return
	default:
		fmt.Fprintf(os.Stderr, "wayfinder-go: unknown command %q\n\n%s", os.Args[1], usage)
		os.Exit(2)
	}

	if errors.Is(err, errFailed) {
		os.Exit(1)
	}

	if err != nil {
		fmt.Fprintln(os.Stderr, "wayfinder-go:", err)
		os.Exit(1)
	}
}

// run parses the flags every command shares, runs load and prints its
// result as JSON on stdout, the contract the editor plugin reads.
func run(args []string, name string, load func(dir string) (any, error)) error {
	fs := flag.NewFlagSet(name, flag.ExitOnError)
	dir := fs.String("C", ".", "run in `dir` (any directory inside the module)")
	_ = fs.Parse(args)

	out, err := load(*dir)
	if err != nil {
		return err
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(out)
}

func runFunc(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("func", flag.ExitOnError)
	dir := fs.String("C", ".", "run in `dir` (any directory inside the module)")
	_ = fs.Parse(args)

	var positions []funcs.Position
	for _, arg := range fs.Args() {
		pos, err := funcs.ParsePosition(arg)
		if err != nil {
			return err
		}

		positions = append(positions, pos)
	}

	doc, err := funcs.Load(ctx, *dir, positions)
	if err != nil {
		return err
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(doc)
}

func runImpact(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("impact", flag.ExitOnError)
	dir := fs.String("C", ".", "run in `dir` (any directory inside the module)")
	_ = fs.Parse(args)
	if fs.NArg() > 1 {
		return fmt.Errorf("impact takes one ref, got %d", fs.NArg())
	}

	doc, err := impact.Load(ctx, *dir, fs.Arg(0))
	if err != nil {
		return err
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(doc)
}

// errFailed ends the program with 1 after its output said why.
var errFailed = errors.New("tests failed")

func runTests(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("tests", flag.ExitOnError)
	dir := fs.String("C", ".", "run in `dir` (any directory inside the module)")
	execute := fs.Bool("run", false, "run the tests")
	_ = fs.Parse(args)
	if fs.NArg() > 1 {
		return fmt.Errorf("tests takes one ref, after the flags, got %d", fs.NArg())
	}

	doc, err := impact.LoadTests(ctx, *dir, fs.Arg(0))
	if err != nil {
		return err
	}

	if *execute {
		if err := doc.RunTests(ctx); err != nil {
			return err
		}
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	// for reading as much as for parsing: -> and & as they are
	enc.SetEscapeHTML(false)
	if err := enc.Encode(doc); err != nil {
		return err
	}

	if doc.Run != nil && !doc.Run.OK {
		return errFailed
	}

	return nil
}

func runPkg(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("pkg", flag.ExitOnError)
	dir := fs.String("C", ".", "run in `dir` (any directory inside the module)")
	_ = fs.Parse(args)
	if fs.NArg() > 1 {
		return fmt.Errorf("pkg takes one package, got %d", fs.NArg())
	}

	doc, err := pkgview.Load(ctx, *dir, fs.Arg(0))
	if err != nil {
		return err
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(doc)
}
