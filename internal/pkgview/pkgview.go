// Package pkgview describes one package of a module for the viewer: its API
// grouped as godoc groups it (constructors, methods, typed constants and
// variables under their type), every struct's fields, how much the other
// packages of the module use each part, and what the package imports and is
// imported by within the module.
//
// Only the package and the module's packages that import it are
// type-checked from source; everything else comes from export data.
package pkgview

import (
	"context"
	"fmt"
	"go/ast"
	"go/doc"
	"go/token"
	"go/types"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strconv"
	"strings"

	"golang.org/x/tools/go/packages"

	"github.com/shrukan/wayfinder/internal/funcs"
	"github.com/shrukan/wayfinder/internal/golist"
	"github.com/shrukan/wayfinder/internal/pkggraph"
	"github.com/shrukan/wayfinder/internal/tree"
)

// Load describes the package target of the module that contains dir.
// target is an import path, a path relative to the module path, or a
// directory; empty means the package in dir.
func Load(ctx context.Context, dir, target string) (*tree.Doc, error) {
	root, err := golist.ModuleRoot(ctx, dir)
	if err != nil {
		return nil, err
	}

	g, err := pkggraph.Load(ctx, root)
	if err != nil {
		return nil, err
	}

	p := find(g, dir, target)
	if p == nil {
		if target == "" {
			target = dir
		}

		return nil, fmt.Errorf("no package of %s at %s", g.Module, target)
	}

	cfg := &packages.Config{
		Context: ctx,
		Dir:     root,
		Mode: packages.NeedName | packages.NeedFiles | packages.NeedCompiledGoFiles | packages.NeedSyntax |
			packages.NeedTypes | packages.NeedTypesInfo | packages.NeedImports,
	}
	// the importers as roots too: their uses then point at the very objects
	// of the package, which is type-checked once, from source
	pkgs, err := packages.Load(cfg, append([]string{p.Path}, p.Importers...)...)
	if err != nil {
		return nil, fmt.Errorf("load packages: %w", err)
	}

	out := &tree.Doc{View: "pkg", Module: g.Module, Roots: []*tree.Node{}}
	var target_ *packages.Package
	var others []*packages.Package
	for _, lp := range pkgs {
		for _, e := range lp.Errors {
			out.Warnings = append(out.Warnings, e.Error())
		}

		if lp.PkgPath == p.Path {
			target_ = lp
		} else {
			others = append(others, lp)
		}
	}

	if target_ == nil || target_.Types == nil || len(target_.Syntax) == 0 {
		return nil, fmt.Errorf("could not load %s", p.Path)
	}

	d := &describer{p: target_, graph: g, uses: countUses(target_.Types, others)}
	out.Roots = append(out.Roots, d.describe(p))
	return out, nil
}

// find picks the package target names, or the one in dir.
func find(g *pkggraph.Graph, dir, target string) *pkggraph.Package {
	var dirs []string
	if target == "" {
		if abs, err := filepath.Abs(dir); err == nil {
			dirs = append(dirs, abs)
		}
	} else if abs, err := filepath.Abs(target); err == nil {
		if fi, err := os.Stat(abs); err == nil && fi.IsDir() {
			dirs = append(dirs, abs)
		}
	}

	for i := range g.Packages {
		p := &g.Packages[i]
		if target != "" && (p.Path == target || p.Path == g.Module+"/"+strings.TrimPrefix(target, "./")) {
			return p
		}

		for _, d := range dirs {
			if p.Dir == d {
				return p
			}
		}
	}

	return nil
}

// use is how much the other packages of the module use one object, and
// where.
type use struct {
	n     int
	pkgs  map[string]bool
	sites []site
}

// site is one place another package uses an object: in which function.
type site struct {
	pkg string // the package's name
	fn  string // the function it is in; "" at package level
	pos token.Position
}

func countUses(target *types.Package, others []*packages.Package) map[types.Object]*use {
	uses := map[types.Object]*use{}
	for _, op := range others {
		if op.TypesInfo == nil {
			continue
		}

		for _, f := range op.Syntax {
			for _, decl := range f.Decls {
				fn := ""
				if fd, ok := decl.(*ast.FuncDecl); ok {
					fn = fnName(fd)
				}

				ast.Inspect(decl, func(n ast.Node) bool {
					id, ok := n.(*ast.Ident)
					if !ok {
						return true
					}

					obj := op.TypesInfo.Uses[id]
					if obj == nil || obj.Pkg() != target {
						return true
					}

					obj = origin(obj)
					u := uses[obj]
					if u == nil {
						u = &use{pkgs: map[string]bool{}}
						uses[obj] = u
					}

					u.n++
					u.pkgs[op.PkgPath] = true
					u.sites = append(u.sites, site{pkg: op.Types.Name(), fn: fn, pos: op.Fset.Position(id.Pos())})
					return true
				})
			}
		}
	}

	return uses
}

// origin maps an instantiated generic method or field to its declaration.
func origin(obj types.Object) types.Object {
	switch o := obj.(type) {
	case *types.Func:
		return o.Origin()
	case *types.Var:
		return o.Origin()
	}

	return obj
}

type describer struct {
	p     *packages.Package
	graph *pkggraph.Graph
	uses  map[types.Object]*use
	// the uses badged since it was last reset: a type with everything
	// below it, its constructors, methods and fields
	badged int
	fns    map[*types.Func]*fnInfo
	lines  map[string][]string // source lines by file, to show uses
}

func (d *describer) at(pos token.Pos) *tree.Loc { return tree.At(d.p.Fset, pos) }

func (d *describer) q(p *types.Package) string {
	if p == d.p.Types {
		return ""
	}

	return p.Name()
}

func (d *describer) used(obj types.Object) int {
	if u := d.uses[obj]; u != nil {
		return u.n
	}

	return 0
}

// usesBadge says how much the rest of the module uses obj.
func (d *describer) usesBadge(obj types.Object) []string {
	u := d.uses[obj]
	if u == nil {
		return []string{"not used outside"}
	}

	d.badged += u.n
	return []string{fmt.Sprintf("used ×%d in %d pkg%s", u.n, len(u.pkgs), plural(len(u.pkgs)))}
}

func (d *describer) rel(path string) string {
	if path == d.graph.Module {
		return path
	}

	return strings.TrimPrefix(path, d.graph.Module+"/")
}

func (d *describer) describe(p *pkggraph.Package) *tree.Node {
	files := d.p.Syntax
	// before go/doc, which changes the syntax even with PreserveAST: it
	// drops unexported declarations and function bodies
	d.lines = map[string][]string{}
	d.index()
	stateNodes := d.state()
	fileNodes := d.files()
	dp, err := doc.NewFromFiles(d.p.Fset, files, d.p.PkgPath, doc.PreserveAST)
	if err != nil {
		dp = &doc.Package{}
	}

	root := &tree.Node{
		Label:  d.rel(p.Path),
		Kind:   "package",
		Doc:    strings.TrimSpace(dp.Doc),
		Badges: d.stats(len(p.Importers), len(p.Imports)),
	}
	if dp.Doc != "" {
		root.Detail = dp.Synopsis(dp.Doc)
	}

	// where the package is introduced: the file with its doc comment
	for _, f := range files {
		if root.Loc == nil || f.Doc != nil {
			root.Loc = d.at(f.Name.Pos())
			if f.Doc != nil {
				break
			}
		}
	}

	var typeNodes, varNodes, constNodes []*tree.Node
	var typeUse, varUse, constUse []int
	for _, t := range dp.Types {
		n, used := d.typeNode(t)
		if n != nil {
			typeNodes, typeUse = append(typeNodes, n), append(typeUse, used)
		}
	}

	for _, v := range dp.Vars {
		for _, n := range d.valueNodes(v, "var") {
			varNodes, varUse = append(varNodes, n.node), append(varUse, n.used)
		}
	}

	for _, v := range dp.Consts {
		for _, n := range d.valueNodes(v, "const") {
			constNodes, constUse = append(constNodes, n.node), append(constUse, n.used)
		}
	}

	group := func(label string, ns []*tree.Node, used []int) {
		if len(ns) == 0 {
			return
		}

		// the most used first: where a reader starts
		idx := make([]int, len(ns))
		for i := range idx {
			idx[i] = i
		}

		sort.SliceStable(idx, func(a, b int) bool {
			if used[idx[a]] != used[idx[b]] {
				return used[idx[a]] > used[idx[b]]
			}

			return ns[idx[a]].Label < ns[idx[b]].Label
		})
		sorted := make([]*tree.Node, len(ns))
		for i, j := range idx {
			sorted[i] = ns[j]
		}

		root.Children = append(root.Children, &tree.Node{
			Label:    fmt.Sprintf("%s (%d)", label, len(ns)),
			Kind:     "group",
			Children: sorted,
		})
	}
	entries, entryUse := d.entryPoints()
	group("entry points", entries, entryUse)
	group("types", typeNodes, typeUse)
	group("vars", varNodes, varUse)
	group("consts", constNodes, constUse)
	if len(stateNodes) > 0 {
		root.Children = append(root.Children, &tree.Node{
			Label: fmt.Sprintf("state (%d)", len(stateNodes)), Kind: "group", Children: stateNodes,
		})
	}

	root.Children = append(root.Children, &tree.Node{
		Label: fmt.Sprintf("files (%d)", len(fileNodes)), Kind: "group", Children: fileNodes,
	})
	d.packages(root, "imports", p.Imports)
	d.packages(root, "imported by", p.Importers)
	return root
}

// packages adds a group of the module's packages, by path.
func (d *describer) packages(root *tree.Node, label string, paths []string) {
	if len(paths) == 0 {
		return
	}

	byPath := map[string]*pkggraph.Package{}
	for i := range d.graph.Packages {
		byPath[d.graph.Packages[i].Path] = &d.graph.Packages[i]
	}

	g := &tree.Node{Label: fmt.Sprintf("%s (%d)", label, len(paths)), Kind: "group"}
	for _, path := range paths {
		// opens in place into its own view: the import graph, walked
		n := &tree.Node{Label: d.rel(path), Kind: "package", Badges: []string{"path " + path}, Expand: []string{"pkg", path}}
		if p := byPath[path]; p != nil {
			n.Detail = p.Doc
			if len(p.Files) > 0 {
				n.Loc = &tree.Loc{File: p.Files[0], Line: 1, Col: 1}
			}

			n.Badges = []string{fmt.Sprintf("imported by %d", len(p.Importers))}
		}

		g.Children = append(g.Children, n)
	}

	root.Children = append(root.Children, g)
}

func (d *describer) funcNode(f *doc.Func, kind string) (*tree.Node, int) {
	n := &tree.Node{Label: f.Name, Kind: kind, Doc: strings.TrimSpace(f.Doc), Loc: d.at(f.Decl.Name.Pos())}
	obj, _ := d.p.TypesInfo.Defs[f.Decl.Name].(*types.Func)
	if obj == nil {
		return n, 0
	}

	n.Sig = funcs.Short(obj.Type().(*types.Signature))
	if f.Doc != "" {
		n.Detail = synopsis(f.Doc)
	}

	n.Badges = d.usesBadge(obj)
	return n, d.used(obj)
}

func (d *describer) typeNode(t *doc.Type) (*tree.Node, int) {
	var spec *ast.TypeSpec
	for _, s := range t.Decl.Specs {
		if ts, ok := s.(*ast.TypeSpec); ok && ts.Name.Name == t.Name {
			spec = ts
		}
	}

	if spec == nil {
		return nil, 0
	}

	tn, _ := d.p.TypesInfo.Defs[spec.Name].(*types.TypeName)
	if tn == nil {
		return nil, 0
	}

	// ranked by how much it is used with all it has: a type reached
	// through its constructor is used as much as one named outright
	d.badged = 0
	n := &tree.Node{
		Label:  t.Name,
		Kind:   "type",
		Detail: funcs.TypeKind(tn),
		Doc:    strings.TrimSpace(t.Doc),
		Loc:    d.at(spec.Name.Pos()),
		Badges: d.usesBadge(tn),
	}

	if sites := d.sitesNode(tn); sites != nil {
		n.Children = append(n.Children, sites)
	}

	switch u := tn.Type().Underlying().(type) {
	case *types.Struct:
		if st, ok := spec.Type.(*ast.StructType); ok {
			n.Children = append(n.Children, d.fields(u, st)...)
		}
	case *types.Interface:
		// the types that implement it, from gopls when first opened
		n.Children = append(n.Children, &tree.Node{
			Label:     "implementations",
			Kind:      "impls",
			Interface: true,
			Loc:       d.at(spec.Name.Pos()),
		})
		if it, ok := spec.Type.(*ast.InterfaceType); ok {
			n.Children = append(n.Children, d.interfaceMethods(it)...)
		}
	}

	for _, v := range t.Consts {
		for _, vn := range d.valueNodes(v, "const") {
			n.Children = append(n.Children, vn.node)
		}
	}

	for _, v := range t.Vars {
		for _, vn := range d.valueNodes(v, "var") {
			n.Children = append(n.Children, vn.node)
		}
	}

	for _, f := range t.Funcs {
		fn, _ := d.funcNode(f, "func")
		fn.Badges = append([]string{"constructor"}, fn.Badges...)
		n.Children = append(n.Children, fn)
	}

	for _, f := range t.Methods {
		if f.Level > 0 {
			continue // promoted from an embedded type: listed there
		}

		fn, _ := d.funcNode(f, "method")
		n.Children = append(n.Children, fn)
	}

	return n, d.badged
}

// fields lists every field of a struct, unexported ones too: they are the
// state its methods work on.
func (d *describer) fields(st *types.Struct, syntax *ast.StructType) []*tree.Node {
	docs := map[token.Pos]string{}
	for _, f := range syntax.Fields.List {
		text := ""
		if f.Doc != nil {
			text = f.Doc.Text()
		} else if f.Comment != nil {
			text = f.Comment.Text()
		}

		if len(f.Names) == 0 {
			docs[f.Type.Pos()] = text
		}

		for _, name := range f.Names {
			docs[name.Pos()] = text
		}
	}

	var out []*tree.Node
	for i := 0; i < st.NumFields(); i++ {
		f := st.Field(i)
		n := &tree.Node{
			Label:  f.Name(),
			Kind:   "field",
			Detail: types.TypeString(f.Type(), d.q),
			Doc:    strings.TrimSpace(docs[f.Pos()]),
			Loc:    d.at(f.Pos()),
		}
		if f.Embedded() {
			n.Badges = append(n.Badges, "embedded")
		}

		if tag := st.Tag(i); tag != "" {
			n.Badges = append(n.Badges, "`"+string(reflect.StructTag(tag))+"`")
		}

		if f.Exported() {
			n.Badges = append(n.Badges, d.usesBadge(f)...)
		}

		out = append(out, n)
	}

	return out
}

func (d *describer) interfaceMethods(it *ast.InterfaceType) []*tree.Node {
	var out []*tree.Node
	for _, m := range it.Methods.List {
		for _, name := range m.Names {
			obj, _ := d.p.TypesInfo.Defs[name].(*types.Func)
			if obj == nil || !obj.Exported() {
				continue
			}

			text := ""
			if m.Doc != nil {
				text = m.Doc.Text()
			} else if m.Comment != nil {
				text = m.Comment.Text()
			}

			n := &tree.Node{
				Label:     name.Name,
				Kind:      "method",
				Interface: true,
				Sig:       funcs.Short(obj.Type().(*types.Signature)),
				Doc:       strings.TrimSpace(text),
				Loc:       d.at(name.Pos()),
				Badges:    d.usesBadge(obj),
			}
			if text != "" {
				n.Detail = synopsis(text)
			}

			out = append(out, n)
		}
	}

	return out
}

type valueNode struct {
	node *tree.Node
	used int
}

// valueNodes lists the exported names one const or var declaration
// declares, each with its type and value.
func (d *describer) valueNodes(v *doc.Value, kind string) []valueNode {
	var out []valueNode
	for _, s := range v.Decl.Specs {
		spec, ok := s.(*ast.ValueSpec)
		if !ok {
			continue
		}

		text := ""
		if spec.Doc != nil {
			text = spec.Doc.Text()
		} else if spec.Comment != nil {
			text = spec.Comment.Text()
		} else if len(v.Decl.Specs) == 1 || v.Doc != "" {
			text = v.Doc
		}

		for i, name := range spec.Names {
			if !name.IsExported() {
				continue
			}

			obj := d.p.TypesInfo.Defs[name]
			if obj == nil {
				continue
			}

			n := &tree.Node{
				Label:  name.Name,
				Kind:   kind,
				Detail: types.TypeString(obj.Type(), d.q),
				Doc:    strings.TrimSpace(text),
				Loc:    d.at(name.Pos()),
			}
			if value := d.value(obj, spec, i); value != "" {
				n.Badges = append(n.Badges, "= "+value)
			}

			n.Badges = append(n.Badges, d.usesBadge(obj)...)
			out = append(out, valueNode{n, d.used(obj)})
		}
	}

	return out
}

// value is a constant's value, or the expression a variable starts with.
func (d *describer) value(obj types.Object, spec *ast.ValueSpec, i int) string {
	if c, ok := obj.(*types.Const); ok {
		v := c.Val().ExactString()
		if s, err := strconv.Unquote(v); err == nil {
			v = strconv.Quote(s)
		}

		return shorten(v, 40)
	}

	if len(spec.Values) == len(spec.Names) {
		return shorten(types.ExprString(spec.Values[i]), 40)
	}

	return ""
}

func shorten(s string, max int) string {
	if r := []rune(s); len(r) > max {
		return string(r[:max-1]) + "…"
	}

	return s
}

func plural(n int) string {
	if n == 1 {
		return ""
	}

	return "s"
}

// synopsis is the first sentence of a doc comment, as godoc shows it.
func synopsis(text string) string {
	var p doc.Package

	return p.Synopsis(text)
}
