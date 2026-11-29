package pkgview

import (
	"context"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shrukan/wayfinder/internal/tree"
)

func render(b *strings.Builder, n *tree.Node, depth int) {
	fmt.Fprintf(b, "%s%s %s", strings.Repeat("  ", depth), n.Kind, n.Label)
	if n.Sig != "" {
		fmt.Fprintf(b, "%s", n.Sig)
	}

	if n.Detail != "" {
		fmt.Fprintf(b, " — %s", n.Detail)
	}

	if len(n.Badges) > 0 {
		fmt.Fprintf(b, " [%s]", strings.Join(n.Badges, ", "))
	}

	if n.Interface {
		b.WriteString(" {interface}")
	}

	if n.Loc != nil {
		fmt.Fprintf(b, " @%s:%d", filepath.Base(n.Loc.File), n.Loc.Line)
	}

	b.WriteString("\n")
	for _, c := range n.Children {
		render(b, c, depth+1)
	}
}

func load(t *testing.T, target string) string {
	t.Helper()
	doc, err := Load(context.Background(), "testdata/pkgmod", target)
	if err != nil {
		t.Fatal(err)
	}

	if len(doc.Warnings) > 0 {
		t.Errorf("warnings: %v", doc.Warnings)
	}

	var b strings.Builder
	for _, r := range doc.Roots {
		render(&b, r, 0)
	}

	return b.String()
}

func TestStore(t *testing.T) {
	got := load(t, "store")
	// UPDATE_GOLDEN=1 go test ./internal/pkgview writes what it got
	golden := filepath.Join("testdata", "store.golden")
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
		t.Errorf("got:\n%s", got)
	}
}

// the package in -C's directory, found without naming it
func TestByDir(t *testing.T) {
	doc, err := Load(context.Background(), "testdata/pkgmod/cache", "")
	if err != nil {
		t.Fatal(err)
	}

	if doc.Roots[0].Label != "cache" {
		t.Errorf("got %q, want cache", doc.Roots[0].Label)
	}
}

func TestUnknown(t *testing.T) {
	if _, err := Load(context.Background(), "testdata/pkgmod", "nope"); err == nil {
		t.Error("no error for a package that is not there")
	}
}

// cognitive complexity as gocognit counts it, on gocognit's own examples
func TestCognitive(t *testing.T) {
	src := `package x

func SumOfPrimes(max int) int {
	var total int
OUT:
	for i := 1; i < max; i++ {
		for j := 2; j < i; j++ {
			if i%j == 0 {
				continue OUT
			}
		}
		total += i
	}
	return total
}

func GetWords(number int) string {
	switch number {
	case 1:
		return "one"
	case 2:
		return "a couple"
	default:
		return "lots"
	}
}

func Logic(a, b, c, d bool) bool {
	return a && b && c || d
}
`
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, "x.go", src, 0)
	if err != nil {
		t.Fatal(err)
	}

	want := map[string]int{"SumOfPrimes": 7, "GetWords": 1, "Logic": 2}
	for _, decl := range f.Decls {
		fd := decl.(*ast.FuncDecl)
		if got := cognitive(fd, nil, nil); got != want[fd.Name.Name] {
			t.Errorf("%s: got %d, want %d", fd.Name.Name, got, want[fd.Name.Name])
		}
	}
}
