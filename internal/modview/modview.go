// Package modview is the module as a whole, where exploring starts: its
// packages as a directory tree, each with how central it is, and its
// commands where a package uses a CLI library. Packages and commands are
// filled in when opened, by the pkg and cmds views.
package modview

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/shrukan/wayfinder/internal/golist"
	"github.com/shrukan/wayfinder/internal/pkggraph"
	"github.com/shrukan/wayfinder/internal/tree"
)

// cliLibraries are the import paths whose use means a module has commands
// for the cmds view to find.
var cliLibraries = []string{"github.com/urfave/cli", "github.com/spf13/cobra"}

// Load describes the module that contains dir. Only `go list` runs: the
// rest waits until a package is opened.
func Load(ctx context.Context, dir string) (*tree.Doc, error) {
	root, err := golist.ModuleRoot(ctx, dir)
	if err != nil {
		return nil, err
	}

	listed, err := golist.List(ctx, root, false)
	if err != nil {
		return nil, err
	}

	return Build(listed), nil
}

// Build turns a module's listing into its tree.
func Build(listed []golist.Package) *tree.Doc {
	g := pkggraph.Build(listed)
	doc := &tree.Doc{View: "module", Module: g.Module, Roots: []*tree.Node{}}

	if usesCLI(listed) {
		doc.Roots = append(doc.Roots, &tree.Node{
			Label:  "commands",
			Kind:   "group",
			Detail: "what the program can do, as its users type it",
			Expand: []string{"cmds"},
		})
	}

	top := &dir{}
	for i := range g.Packages {
		p := &g.Packages[i]
		rel := strings.TrimPrefix(p.Path, g.Module)
		rel = strings.TrimPrefix(rel, "/")
		top.add(splitPath(rel), p, g.Module)
	}

	doc.Roots = append(doc.Roots, &tree.Node{
		Label:    fmt.Sprintf("packages (%d)", len(g.Packages)),
		Kind:     "group",
		Children: top.nodes(),
	})
	return doc
}

func usesCLI(listed []golist.Package) bool {
	for _, lp := range listed {
		if lp.Module == nil || !lp.Module.Main {
			continue
		}

		for _, imp := range lp.Imports {
			for _, lib := range cliLibraries {
				if imp == lib || strings.HasPrefix(imp, lib+"/") {
					return true
				}
			}
		}
	}

	return false
}

func splitPath(rel string) []string {
	if rel == "" {
		return nil
	}

	return strings.Split(rel, "/")
}

// dir is one directory of the module: the package in it, if any, and the
// directories below.
type dir struct {
	name   string
	pkg    *pkggraph.Package
	module string
	subs   map[string]*dir
}

func (d *dir) add(segs []string, p *pkggraph.Package, module string) {
	if len(segs) == 0 {
		d.pkg, d.module = p, module
		return
	}

	if d.subs == nil {
		d.subs = map[string]*dir{}
	}

	sub := d.subs[segs[0]]
	if sub == nil {
		sub = &dir{name: segs[0]}
		d.subs[segs[0]] = sub
	}

	sub.add(segs[1:], p, module)
}

// weight is how much the module relies on what is below d: each package
// counts once and once more for each package that imports it. A vendored
// fork weighs little, the code the module is built on much.
func (d *dir) weight() int {
	w := 0
	if d.pkg != nil {
		w += 1 + len(d.pkg.Importers)
	}

	for _, sub := range d.subs {
		w += sub.weight()
	}

	return w
}

// lines is how much code is below d to read: the lines of its packages'
// Go files, tests left out.
func (d *dir) lines() int {
	n := 0
	if d.pkg != nil {
		n += packageLines(d.pkg)
	}

	for _, sub := range d.subs {
		n += sub.lines()
	}

	return n
}

func packageLines(p *pkggraph.Package) int {
	n := 0
	for _, f := range p.Files {
		data, err := os.ReadFile(f)
		if err != nil {
			continue
		}

		n += bytes.Count(data, []byte("\n"))
		if len(data) > 0 && data[len(data)-1] != '\n' {
			n++
		}
	}

	return n
}

// size writes a number of lines compactly: 840 lines, 12k lines.
func size(lines int) string {
	switch {
	case lines >= 10000:
		return fmt.Sprintf("%dk lines", (lines+500)/1000)
	case lines >= 1000:
		return fmt.Sprintf("%.1fk lines", float64(lines)/1000)
	}

	return fmt.Sprintf("%d line%s", lines, plural(lines))
}

func (d *dir) count() int {
	n := 0
	if d.pkg != nil {
		n++
	}

	for _, sub := range d.subs {
		n += sub.count()
	}

	return n
}

// nodes are d's contents: its own package first, then what is below it.
func (d *dir) nodes() []*tree.Node {
	var out []*tree.Node
	if d.pkg != nil {
		out = append(out, packageNode(d.pkg, d.module))
	}

	return append(out, d.below()...)
}

// below is what is in d's directories, the heaviest first (alphabetical
// among equals), each chain of directories without a package of its own
// read as one (src/go/public/). A directory with a package is that
// package, with what is below it after its view.
func (d *dir) below() []*tree.Node {
	var out []*tree.Node

	type entry struct {
		label  string
		sub    *dir
		weight int
	}
	var entries []entry
	for name, sub := range d.subs {
		label := name
		for sub.pkg == nil && len(sub.subs) == 1 {
			for next, s := range sub.subs {
				label += "/" + next
				sub = s
			}
		}

		entries = append(entries, entry{label, sub, sub.weight()})
	}

	sort.Slice(entries, func(i, j int) bool {
		if entries[i].weight != entries[j].weight {
			return entries[i].weight > entries[j].weight
		}

		return entries[i].label < entries[j].label
	})
	for _, e := range entries {
		if e.sub.pkg != nil {
			// a directory with a package reads as the package, in one step
			n := packageNode(e.sub.pkg, e.sub.module)
			n.Label = e.label
			if more := e.sub.below(); len(more) > 0 {
				below := e.sub.count() - 1
				n.Badges = append(n.Badges, fmt.Sprintf("%d package%s below", below, plural(below)))
				n.More = []*tree.Node{{
					Label:    fmt.Sprintf("packages below (%d)", below),
					Kind:     "group",
					Children: more,
				}}
			}

			out = append(out, n)

			continue
		}

		n := e.sub.count()
		out = append(out, &tree.Node{
			Label:    e.label + "/",
			Kind:     "dir",
			Badges:   []string{fmt.Sprintf("%d package%s", n, plural(n)), size(e.sub.lines())},
			Children: e.sub.nodes(),
		})
	}

	return out
}

func plural(n int) string {
	if n == 1 {
		return ""
	}

	return "s"
}

// packageNode is a package to open: its doc, how central it is, and what
// fills it in.
func packageNode(p *pkggraph.Package, module string) *tree.Node {
	label := filepath.Base(p.Path)
	if p.Path == module {
		label = p.Path
	}

	n := &tree.Node{
		Label:  label,
		Kind:   "package",
		Detail: p.Doc,
		Expand: []string{"pkg", p.Path},
		Badges: []string{
			fmt.Sprintf("imported by %d", len(p.Importers)),
			fmt.Sprintf("imports %d", len(p.Imports)),
			size(packageLines(p)),
		},
	}
	if p.Name != "" && p.Name != filepath.Base(p.Path) {
		n.Pkg = p.Name
	}

	if len(p.Files) > 0 {
		n.Loc = &tree.Loc{File: p.Files[0], Line: 1, Col: 1}
	}

	if p.Error != "" {
		n.Badges = append(n.Badges, "error")
	}

	return n
}
