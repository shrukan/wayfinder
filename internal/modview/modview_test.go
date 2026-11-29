package modview

import (
	"context"
	"fmt"
	"strings"
	"testing"

	"github.com/shrukan/wayfinder/internal/tree"
)

func render(b *strings.Builder, n *tree.Node, depth int) {
	fmt.Fprintf(b, "%s%s %s", strings.Repeat("  ", depth), n.Kind, n.Label)
	if n.Pkg != "" {
		fmt.Fprintf(b, " · %s", n.Pkg)
	}

	if len(n.Badges) > 0 {
		fmt.Fprintf(b, " [%s]", strings.Join(n.Badges, ", "))
	}

	if len(n.Expand) > 0 {
		fmt.Fprintf(b, " <%s>", strings.Join(n.Expand, " "))
	}

	b.WriteString("\n")
	for _, c := range n.Children {
		render(b, c, depth+1)
	}
}

func load(t *testing.T, dir string) string {
	t.Helper()
	doc, err := Load(context.Background(), dir)
	if err != nil {
		t.Fatal(err)
	}

	var b strings.Builder
	for _, r := range doc.Roots {
		render(&b, r, 0)
	}

	return b.String()
}

// a module without a CLI: its packages, each opening into its pkg view
func TestPackages(t *testing.T) {
	got := load(t, "../pkgview/testdata/pkgmod")
	// the most relied on first: store, imported twice, then util
	want := `group packages (4)
  package store [imported by 2, imports 1, 142 lines] <pkg example.com/pkgmod/store>
  package util [imported by 1, imports 0, 7 lines] <pkg example.com/pkgmod/util>
  package app · main [imported by 0, imports 1, 19 lines] <pkg example.com/pkgmod/app>
  package cache [imported by 0, imports 1, 13 lines] <pkg example.com/pkgmod/cache>
`
	if got != want {
		t.Errorf("got:\n%s", got)
	}
}

// a module with a CLI gets its commands first; a directory holding a
// package and packages below shows both
func TestCommandsAndDirectories(t *testing.T) {
	got := load(t, "../cmds/testdata/cmdsmod")
	if !strings.HasPrefix(got, "group commands <cmds>\n") {
		t.Errorf("no commands first:\n%s", got)
	}

	if !strings.Contains(got, "  dir v3app/ [2 packages, ") || !strings.Contains(got, " lines]\n    package v3app · main") ||
		!strings.Contains(got, "    package sub ") {
		t.Errorf("v3app is not a directory with its package and sub:\n%s", got)
	}
}
