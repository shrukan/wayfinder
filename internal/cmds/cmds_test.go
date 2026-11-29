package cmds

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shrukan/wayfinder/internal/tree"
)

// testdata/cmdsmod uses the real libraries, in the styles their own docs
// show, plus wiring a plain walk over nested literals would miss: across
// functions and packages, into a library module (testdata/libmod, whose
// unmounted Example must not show up), names computed from constants, and
// flags in each library's spelling: v1's "name, alias" and EnvVar list, v2's
// EnvVars, v3's Sources and lists shared through variables, functions and
// slices.Concat, helpers that build one flag per call with a computed name
// (labelled by the call, with its own arguments), struct fields, and cobra's
// pflag calls, persistent sets, a FlagSet held
// in a variable and MarkFlagRequired.
// testdata/cmds.golden holds the tree; UPDATE_GOLDEN=1 go test
// ./internal/cmds writes what the test got.

func TestLoad(t *testing.T) {
	dir, err := filepath.Abs("testdata/cmdsmod")
	if err != nil {
		t.Fatal(err)
	}

	// start in a subdirectory: the tree must cover the whole module
	doc, err := Load(context.Background(), filepath.Join(dir, "v3app", "sub"))
	if err != nil {
		t.Fatal(err)
	}

	if len(doc.Warnings) > 0 {
		t.Errorf("warnings: %v", doc.Warnings)
	}

	if doc.Module != "example.com/cmdsmod" {
		t.Errorf("module = %q", doc.Module)
	}

	var b strings.Builder
	for _, r := range doc.Roots {
		render(&b, r, 0, dir)
	}

	got := "\n" + b.String()
	golden := filepath.Join("testdata", "cmds.golden")
	if os.Getenv("UPDATE_GOLDEN") != "" {
		if err := os.WriteFile(golden, []byte(got), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	want, err := os.ReadFile(golden)
	if err != nil {
		t.Fatal(err)
	}

	if got != string(want) {
		t.Errorf("tree:\n%s\nwant:\n%s", got, want)
	}
}

func render(b *strings.Builder, n *tree.Node, depth int, root string) {
	fmt.Fprintf(b, "%s%s %s", strings.Repeat("  ", depth), n.Kind, n.Label)
	if n.Detail != "" {
		fmt.Fprintf(b, " — %s", n.Detail)
	}

	if len(n.Badges) > 0 {
		fmt.Fprintf(b, " [%s]", strings.Join(n.Badges, ", "))
	}

	if n.Loc != nil {
		rel, _ := filepath.Rel(root, n.Loc.File)
		fmt.Fprintf(b, " @%s:%d", filepath.ToSlash(rel), n.Loc.Line)
	}

	if n.Doc != "" {
		fmt.Fprintf(b, " doc=%q", n.Doc)
	}

	b.WriteString("\n")
	for _, c := range n.Children {
		render(b, c, depth+1, root)
	}
}
