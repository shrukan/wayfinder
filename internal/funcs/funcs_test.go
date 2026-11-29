package funcs

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shrukan/wayfinder/internal/tree"
)

// flowapp is the program the call-tree tests use too: a handler with a
// local, a package constant and variable, a function passed as a value, and
// an interface with two implementations.
const want = `
run | (context.Context, *cli.Command) error | func run(ctx context.Context, c *cli.Command) error
  objects objects (8)
    group parameters (2)
      param ctx context.Context [unused]
      param c *cli.Command [used ×1]
    group results (1)
      result error
    group locals (1)
      local store Store [used ×1]
    group types (1)
      type Store — interface [via store]
    group package vars (2)
      const defaultKey — untyped string [used ×1]
      var hooks — []func(key string) [used ×2]
    group func values (1)
      funcval onSaved — used as a value, not called here
    outside 2 objects from the stdlib and other modules
Put | (string) error | func (d *diskStore) Put(key string) error
  objects objects (6)
    group parameters (2)
      param d *diskStore [receiver, used ×2]
      param key string [used ×1]
    group results (1)
      result error
    group fields (2)
      field d.dir — diskStore [read ×1]
      field d.puts — diskStore [write ×1]
    group types (1)
      type diskStore — struct [used ×1]
pick | (bool) main.Store | func pick(memory bool) Store
  objects objects (6)
    group parameters (1)
      param memory bool [used ×1]
    group results (1)
      result Store
    group fields (1)
      field diskStore.dir — diskStore [write ×1]
    group types (3)
      type Store — interface [used ×1]
      type diskStore — struct [used ×1]
      type memStore — struct [used ×1]
`

func TestLoad(t *testing.T) {
	dir, err := filepath.Abs("../cmds/testdata/cmdsmod")
	if err != nil {
		t.Fatal(err)
	}

	file := filepath.Join(dir, "flowapp", "main.go")
	src, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}

	lineOf := func(prefix string) int {
		for i, l := range strings.Split(string(src), "\n") {
			if strings.HasPrefix(l, prefix) {
				return i + 1
			}
		}

		t.Fatalf("no line starts with %q", prefix)
		return 0
	}
	doc, err := Load(context.Background(), dir, []Position{
		{File: file, Line: lineOf("func run(")},
		{File: file, Line: lineOf("func (d *diskStore) Put(")},
		{File: file, Line: lineOf("func pick(")},
	})
	if err != nil {
		t.Fatal(err)
	}

	var b strings.Builder
	for _, f := range doc.Funcs {
		if f.Error != "" {
			t.Fatalf("%s:%d: %s", f.File, f.Line, f.Error)
		}

		fmt.Fprintf(&b, "%s | %s | %s\n", f.Name, f.Short, f.Signature)
		render(&b, f.Objects, 1)
	}

	if got := "\n" + b.String(); got != want {
		t.Errorf("got:\n%s\nwant:\n%s", got, want)
	}

	// a line with no function declaration says so instead of failing
	doc, err = Load(context.Background(), dir, []Position{{File: file, Line: 1}})
	if err != nil || len(doc.Funcs) != 1 || doc.Funcs[0].Error == "" {
		t.Errorf("line 1: got %+v, %v", doc.Funcs, err)
	}
}

func render(b *strings.Builder, n *tree.Node, depth int) {
	fmt.Fprintf(b, "%s%s %s", strings.Repeat("  ", depth), n.Kind, n.Label)
	if n.Detail != "" {
		fmt.Fprintf(b, " — %s", n.Detail)
	}

	if len(n.Badges) > 0 {
		fmt.Fprintf(b, " [%s]", strings.Join(n.Badges, ", "))
	}

	b.WriteString("\n")
	for _, c := range n.Children {
		render(b, c, depth+1)
	}
}
