// Package cmds finds the command tree of urfave/cli and cobra programs by
// reading their source: which commands exist, how they nest, and which
// function each one runs. Nothing is built or executed.
//
// Commands are values, so finding the tree means following values. A
// command comes into being at a site: a composite literal of a command type,
// or a call to a constructor such as cli.NewApp. From there the analysis
// follows it through variables, function results, parameters, append and
// slice literals, and attaches what field assignments and AddCommand calls
// add to it. It is a flow-insensitive over-approximation: a value assigned
// anywhere counts everywhere, which is right for the way CLIs are wired.
package cmds

import (
	"context"
	"fmt"
	"go/ast"
	"go/constant"
	"go/token"
	"go/types"
	"sort"
	"strings"

	"golang.org/x/tools/go/packages"
	"golang.org/x/tools/go/types/typeutil"

	"github.com/shrukan/wayfinder/internal/funcs"
	"github.com/shrukan/wayfinder/internal/golist"
	"github.com/shrukan/wayfinder/internal/tree"
)

// Load analyzes the module that contains dir.
func Load(ctx context.Context, dir string) (*tree.Doc, error) {
	root, err := golist.ModuleRoot(ctx, dir)
	if err != nil {
		return nil, err
	}

	listed, err := golist.List(ctx, root, true)
	if err != nil {
		return nil, err
	}

	// Only a package that imports a CLI library can create or wire up
	// commands, so only those are type-checked from source; everything else
	// comes from export data. On a large module this is the difference
	// between seconds and minutes. Dependencies count too: a program often
	// mounts commands a library module builds, and those are followed into
	// the library's source.
	doc := &tree.Doc{View: "cmds", Roots: []*tree.Node{}}
	var paths []string
	for _, p := range listed {
		if p.Module != nil && p.Module.Main {
			doc.Module = p.Module.Path
		}

		if isFrameworkPackage(p.ImportPath) {
			continue
		}

		for _, imp := range p.Imports {
			if frameworkFor(imp) != nil {
				paths = append(paths, p.ImportPath)
				break
			}
		}
	}

	if len(paths) == 0 {
		doc.Warnings = append(doc.Warnings, "no package imports urfave/cli or cobra")
		return doc, nil
	}

	cfg := &packages.Config{
		Context: ctx,
		Dir:     root,
		Mode: packages.NeedName | packages.NeedFiles | packages.NeedSyntax |
			packages.NeedTypes | packages.NeedTypesInfo | packages.NeedImports | packages.NeedModule,
	}
	pkgs, err := packages.Load(cfg, paths...)
	if err != nil {
		return nil, fmt.Errorf("load packages: %w", err)
	}

	a := newAnalyzer()
	for _, p := range pkgs {
		for _, e := range p.Errors {
			if len(doc.Warnings) < 20 {
				doc.Warnings = append(doc.Warnings, e.Error())
			}
		}

		if p.TypesInfo == nil {
			continue
		}

		a.fset = p.Fset
		a.index(p)
	}

	a.attach()
	doc.Roots = a.roots()
	return doc, nil
}

// ref is an expression together with the package whose type information
// describes it. A ref with v set stands for the value of a variable (a named
// result returned by a bare return).
type ref struct {
	e ast.Expr
	p *packages.Package
	v *types.Var
}

// site is one place a command or a flag is created.
type site struct {
	id   int
	kind string // "command" or "flag"
	fw   *framework
	pos  token.Pos
	p    *packages.Package
	at   ast.Expr // the literal or call that creates it
	// set holds every value given to a field, by literal or assignment, in
	// source order.
	set   map[string][]ref
	added []ref // AddCommand arguments

	children   []*site
	unresolved []ref
	isChild    bool

	// a command's flags; for a flag, what the source says about it beyond
	// its fields
	flags          []flagUse
	flagUnresolved []ref
	flagType       string
	persistent     bool
	required       bool
}

type fieldSet struct {
	recv  ref
	field string
	value ref
}

type analyzer struct {
	fset    *token.FileSet
	sites   []*site
	siteAt  map[ast.Expr]*site
	values  map[*types.Var][]ref
	returns map[*types.Func][]ref
	sets    []fieldSet
	adds    []fieldSet // recv and value; field unused
	pflags  []pflagDef
	marks   []mark

	busy map[any]bool
	memo map[any][]*site

	// bind fixes parameters to one call's arguments while a value computed
	// per call is evaluated
	bind map[*types.Var]ref
}

func newAnalyzer() *analyzer {
	return &analyzer{
		siteAt:  map[ast.Expr]*site{},
		values:  map[*types.Var][]ref{},
		returns: map[*types.Func][]ref{},
		busy:    map[any]bool{},
		memo:    map[any][]*site{},
	}
}

// classify reports whether t (through pointers) is a command type.
func classify(t types.Type) *framework {
	for {
		ptr, ok := types.Unalias(t).(*types.Pointer)
		if !ok {
			break
		}

		t = ptr.Elem()
	}

	named, ok := types.Unalias(t).(*types.Named)
	if !ok || named.Obj().Pkg() == nil {
		return nil
	}

	fw := frameworkFor(named.Obj().Pkg().Path())
	if fw == nil || !fw.types[named.Obj().Name()] {
		return nil
	}

	return fw
}

// commandish reports whether values of t can carry commands: a command, or a
// slice or array of them (v1's named `Commands` slice included).
func commandish(t types.Type) bool {
	if t == nil {
		return false
	}

	if classify(t) != nil {
		return true
	}

	switch u := t.Underlying().(type) {
	case *types.Slice:
		return commandish(u.Elem())
	case *types.Array:
		return commandish(u.Elem())
	}

	return false
}

// stringish reports whether t is a string or a slice or array of them, the
// values a command's name can be computed from.
func stringish(t types.Type) bool {
	switch u := t.Underlying().(type) {
	case *types.Basic:
		return u.Info()&types.IsString != 0
	case *types.Slice:
		return stringish(u.Elem())
	case *types.Array:
		return stringish(u.Elem())
	}

	return false
}

// tracked reports whether the analysis records the values of variables of t.
func tracked(t types.Type) bool { return carries(t) || stringish(t) }

func (a *analyzer) newSite(fw *framework, pos token.Pos, p *packages.Package, at ast.Expr) *site {
	s := &site{id: len(a.sites), kind: "command", fw: fw, pos: pos, p: p, at: at, set: map[string][]ref{}}
	a.sites = append(a.sites, s)
	a.siteAt[at] = s
	return s
}

// index records every site, variable value, function result, field
// assignment and AddCommand call in p.
func (a *analyzer) index(p *packages.Package) {
	for _, f := range p.Syntax {
		for _, decl := range f.Decls {
			switch d := decl.(type) {
			case *ast.FuncDecl:
				var fn *types.Func
				if obj, ok := p.TypesInfo.Defs[d.Name].(*types.Func); ok {
					fn = obj
				}

				if d.Body != nil {
					a.walk(p, d.Body, fn)
				}
			default:
				a.walk(p, d, nil)
			}
		}
	}
}

// walk indexes n. fn is the function whose return statements n holds; a
// function literal inside it gets its own walk with none.
func (a *analyzer) walk(p *packages.Package, n ast.Node, fn *types.Func) {
	info := p.TypesInfo
	ast.Inspect(n, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.FuncLit:
			a.walk(p, n.Body, nil)
			return false

		case *ast.CompositeLit:
			if fw := classifyFlag(info.TypeOf(n)); fw != nil {
				s := a.newSite(fw, n.Pos(), p, n)
				s.kind = "flag"
				for _, el := range n.Elts {
					if kv, ok := el.(*ast.KeyValueExpr); ok {
						if key, ok := kv.Key.(*ast.Ident); ok {
							s.set[key.Name] = append(s.set[key.Name], ref{e: kv.Value, p: p})
						}
					}
				}
			}

			if classify(info.TypeOf(n)) == nil && classifyFlag(info.TypeOf(n)) == nil {
				a.fieldValues(p, n)
			}

			if fw := classify(info.TypeOf(n)); fw != nil {
				// a literal of a command type, not of a slice of them
				if _, isSlice := info.TypeOf(n).Underlying().(*types.Slice); !isSlice {
					s := a.newSite(fw, n.Pos(), p, n)
					for _, el := range n.Elts {
						if kv, ok := el.(*ast.KeyValueExpr); ok {
							if key, ok := kv.Key.(*ast.Ident); ok {
								s.set[key.Name] = append(s.set[key.Name], ref{e: kv.Value, p: p})
							}
						}
					}
				}
			}

		case *ast.CallExpr:
			callee := typeutil.StaticCallee(info, n)
			if callee == nil {
				break
			}

			callee = callee.Origin()
			sig := callee.Type().(*types.Signature)
			if callee.Pkg() != nil && sig.Recv() == nil {
				if fw := frameworkFor(callee.Pkg().Path()); fw != nil && fw.ctor == callee.Name() {
					a.newSite(fw, n.Pos(), p, n)
				}
			}

			if sig.Recv() != nil && isFlagSet(sig.Recv().Type()) {
				a.indexPflag(p, n, callee, sig)
			}

			if sig.Recv() != nil && classify(sig.Recv().Type()) != nil && len(n.Args) == 1 &&
				(callee.Name() == "MarkFlagRequired" || callee.Name() == "MarkPersistentFlagRequired") {
				if sel, ok := ast.Unparen(n.Fun).(*ast.SelectorExpr); ok {
					a.marks = append(a.marks, mark{recv: ref{e: sel.X, p: p}, name: ref{e: n.Args[0], p: p}})
				}
			}

			if sig.Recv() != nil {
				if fw := classify(sig.Recv().Type()); fw != nil && fw.adder == callee.Name() {
					if sel, ok := ast.Unparen(n.Fun).(*ast.SelectorExpr); ok {
						for _, arg := range n.Args {
							a.adds = append(a.adds, fieldSet{recv: ref{e: sel.X, p: p}, value: ref{e: arg, p: p}})
						}
					}
				}
			}

			// arguments flow into the callee's parameters
			params := sig.Params()
			for i, arg := range n.Args {
				if params.Len() == 0 {
					break
				}

				pi := i
				if pi >= params.Len() {
					if !sig.Variadic() {
						break
					}

					pi = params.Len() - 1
				}

				if param := params.At(pi); tracked(param.Type()) {
					a.values[param] = append(a.values[param], ref{e: arg, p: p})
				}
			}

		case *ast.AssignStmt:
			if len(n.Lhs) != len(n.Rhs) {
				break
			}

			for i, lhs := range n.Lhs {
				a.assign(p, lhs, ref{e: n.Rhs[i], p: p})
			}

		case *ast.ValueSpec:
			for i, name := range n.Names {
				if i < len(n.Values) {
					a.assign(p, name, ref{e: n.Values[i], p: p})
				}
			}

		case *ast.ReturnStmt:
			if fn == nil {
				break
			}

			results := fn.Type().(*types.Signature).Results()
			switch {
			case len(n.Results) == results.Len():
				for i, r := range n.Results {
					if carries(results.At(i).Type()) {
						a.returns[fn] = append(a.returns[fn], ref{e: r, p: p})
					}
				}
			case len(n.Results) == 0:
				// a bare return hands back the named results
				for i := 0; i < results.Len(); i++ {
					if v := results.At(i); carries(v.Type()) {
						a.returns[fn] = append(a.returns[fn], ref{p: p, v: v})
					}
				}
			}
		}

		return true
	})
}

// fieldValues records the values a struct literal of some other type gives
// to fields that can carry commands, flags or strings.
func (a *analyzer) fieldValues(p *packages.Package, lit *ast.CompositeLit) {
	if _, ok := p.TypesInfo.TypeOf(lit).Underlying().(*types.Struct); !ok {
		return
	}

	for _, el := range lit.Elts {
		kv, ok := el.(*ast.KeyValueExpr)
		if !ok {
			continue
		}

		key, ok := kv.Key.(*ast.Ident)
		if !ok {
			continue
		}

		if field, ok := p.TypesInfo.Uses[key].(*types.Var); ok && field.IsField() && tracked(field.Type()) {
			a.values[field.Origin()] = append(a.values[field.Origin()], ref{e: kv.Value, p: p})
		}
	}
}

func (a *analyzer) assign(p *packages.Package, lhs ast.Expr, value ref) {
	info := p.TypesInfo
	switch lhs := ast.Unparen(lhs).(type) {
	case *ast.Ident:
		if v, ok := info.ObjectOf(lhs).(*types.Var); ok && tracked(v.Type()) {
			a.values[v] = append(a.values[v], value)
		}
	case *ast.SelectorExpr:
		sel := info.Selections[lhs]
		if sel == nil || sel.Kind() != types.FieldVal {
			break
		}

		if classify(sel.Recv()) != nil || classifyFlag(sel.Recv()) != nil {
			a.sets = append(a.sets, fieldSet{recv: ref{e: lhs.X, p: p}, field: lhs.Sel.Name, value: value})
		} else if field, ok := sel.Obj().(*types.Var); ok && tracked(field.Type()) {
			// a field of some other struct is followed like a variable
			a.values[field.Origin()] = append(a.values[field.Origin()], value)
		}
	}
}

// attach applies field assignments and AddCommand calls to the sites their
// receivers resolve to, then links every site to its children.
func (a *analyzer) attach() {
	for _, fs := range a.sets {
		for _, s := range a.resolve(fs.recv) {
			s.set[fs.field] = append(s.set[fs.field], fs.value)
		}
	}

	for _, add := range a.adds {
		for _, s := range a.resolve(add.recv) {
			s.added = append(s.added, add.value)
		}
	}

	for _, s := range a.sites {
		if s.kind != "command" {
			continue
		}

		var refs []ref
		for _, field := range s.fw.children {
			refs = append(refs, s.set[field]...)
		}

		refs = append(refs, s.added...)

		seen := map[int]bool{}
		for _, r := range refs {
			for _, item := range a.flatten(r) {
				found := a.resolve(item)
				if len(found) == 0 && !isFieldRead(item) && !isNil(item) {
					s.unresolved = append(s.unresolved, item)
				}

				for _, c := range found {
					if c.kind == "command" && !seen[c.id] && c != s {
						seen[c.id] = true
						s.children = append(s.children, c)
						c.isChild = true
					}
				}
			}
		}
	}

	a.attachFlags()
}

// flatten splits a list-valued expression into its items, so each one that
// cannot be resolved is reported on its own and each element built by a call
// keeps that call. It goes through variables and function results that are
// lists, as far as a list literal.
func (a *analyzer) flatten(r ref) []ref {
	return a.flattenIn(r, map[any]bool{}, 0)
}

func (a *analyzer) flattenIn(r ref, seen map[any]bool, depth int) []ref {
	if r.e == nil || depth > 12 {
		return []ref{r}
	}

	info := r.p.TypesInfo
	isList := func(e ast.Expr) bool {
		_, ok := info.TypeOf(e).Underlying().(*types.Slice)
		return ok
	}
	follow := func(key any, refs []ref) []ref {
		if seen[key] || len(refs) == 0 {
			return nil
		}

		seen[key] = true
		defer delete(seen, key)
		var out []ref
		for _, v := range refs {
			switch {
			case v.e != nil:
				out = append(out, a.flattenIn(v, seen, depth+1)...)
			case v.v != nil && !seen[v.v]:
				// a bare return hands back a named result: its values
				seen[v.v] = true
				for _, val := range a.values[v.v] {
					out = append(out, a.flattenIn(val, seen, depth+1)...)
				}

				delete(seen, v.v)
			}
		}

		return out
	}
	switch e := ast.Unparen(r.e).(type) {
	case *ast.Ident:
		if v, ok := info.Uses[e].(*types.Var); ok && isList(e) && !v.IsField() {
			if out := follow(v, a.values[v]); out != nil {
				return out
			}
		}
	case *ast.SelectorExpr:
		// a list kept in a field of some other struct, as a builder keeps
		// the flags it made
		if sel := info.Selections[e]; sel != nil && sel.Kind() == types.FieldVal && !frameworkField(sel) && isList(e) {
			if field, ok := sel.Obj().(*types.Var); ok {
				if out := follow(field.Origin(), a.values[field.Origin()]); out != nil {
					return out
				}
			}
		}
	}

	return a.flattenOnce(r, seen, depth, follow)
}

func (a *analyzer) flattenOnce(r ref, seen map[any]bool, depth int, follow func(any, []ref) []ref) []ref {
	switch e := ast.Unparen(r.e).(type) {
	case *ast.CompositeLit:
		if _, ok := a.siteAt[e]; !ok {
			var out []ref
			for _, el := range e.Elts {
				if kv, ok := el.(*ast.KeyValueExpr); ok {
					el = kv.Value
				}

				out = append(out, a.flattenIn(ref{e: el, p: r.p}, seen, depth+1)...)
			}

			return out
		}
	case *ast.CallExpr:
		if isBuiltin(r.p.TypesInfo, e, "append") {
			var out []ref
			for _, arg := range e.Args {
				out = append(out, a.flattenIn(ref{e: arg, p: r.p}, seen, depth+1)...)
			}

			return out
		}

		if _, isList := r.p.TypesInfo.TypeOf(e).Underlying().(*types.Slice); isList {
			if fn := typeutil.StaticCallee(r.p.TypesInfo, e); fn != nil {
				if rets, ok := a.returns[fn.Origin()]; ok {
					if out := follow(fn.Origin(), rets); out != nil {
						return out
					}
				}
			}
		}

		// a call without source that passes lists through, as slices.Concat:
		// its arguments are the items, so each that cannot be followed is
		// reported on its own
		if fn := typeutil.StaticCallee(r.p.TypesInfo, e); fn != nil && carries(r.p.TypesInfo.TypeOf(e)) {
			if _, hasSource := a.returns[fn.Origin()]; !hasSource {
				var out []ref
				for _, arg := range e.Args {
					if carries(r.p.TypesInfo.TypeOf(arg)) {
						out = append(out, a.flattenIn(ref{e: arg, p: r.p}, seen, depth+1)...)
					}
				}

				return out
			}
		}
	}

	return []ref{r}
}

// isFieldRead reports whether r reads a struct field, as the first argument
// of `x.Commands = append(x.Commands, …)` does: the command's own children,
// not something to resolve.
func isFieldRead(r ref) bool {
	if r.e == nil {
		return false
	}

	sel, ok := ast.Unparen(r.e).(*ast.SelectorExpr)
	if !ok {
		return false
	}

	s := r.p.TypesInfo.Selections[sel]
	return s != nil && s.Kind() == types.FieldVal && frameworkField(s)
}

// frameworkField reports whether a selection is a field of a command or a
// flag itself.
func frameworkField(sel *types.Selection) bool {
	return classify(sel.Recv()) != nil || classifyFlag(sel.Recv()) != nil
}

func isNil(r ref) bool {
	return r.e != nil && r.p.TypesInfo.Types[r.e].IsNil()
}

func isBuiltin(info *types.Info, call *ast.CallExpr, name string) bool {
	id, ok := ast.Unparen(call.Fun).(*ast.Ident)
	if !ok {
		return false
	}

	b, ok := info.Uses[id].(*types.Builtin)
	return ok && b.Name() == name
}

// resolve returns the sites the value of r can be.
func (a *analyzer) resolve(r ref) []*site {
	if r.v != nil {
		return a.resolveVar(r.v)
	}

	info := r.p.TypesInfo
	e := ast.Unparen(r.e)
	if s, ok := a.siteAt[e]; ok {
		return []*site{s}
	}

	switch e := e.(type) {
	case *ast.UnaryExpr:
		if e.Op == token.AND {
			return a.resolve(ref{e: e.X, p: r.p})
		}
	case *ast.StarExpr:
		return a.resolve(ref{e: e.X, p: r.p})
	case *ast.IndexExpr:
		return a.resolve(ref{e: e.X, p: r.p})
	case *ast.SliceExpr:
		return a.resolve(ref{e: e.X, p: r.p})
	case *ast.CompositeLit:
		var out []*site
		for _, item := range a.flatten(ref{e: e, p: r.p}) {
			out = append(out, a.resolve(item)...)
		}

		return out
	case *ast.CallExpr:
		if isBuiltin(info, e, "append") {
			var out []*site
			for _, item := range a.flatten(ref{e: e, p: r.p}) {
				out = append(out, a.resolve(item)...)
			}

			return out
		}

		fn := typeutil.StaticCallee(info, e)
		if fn == nil {
			return nil
		}

		fn = fn.Origin()
		if rets, ok := a.returns[fn]; ok {
			return a.cached(fn, func() []*site {
				var out []*site
				for _, ret := range rets {
					out = append(out, a.resolve(ret)...)
				}

				return out
			})
		}

		// Without the callee's source, assume commands or flags passed in come
		// back out, as with slices.Concat. Only a call whose result can carry
		// them gets here at all.
		if carries(info.TypeOf(e)) {
			var out []*site
			for _, arg := range e.Args {
				if carries(info.TypeOf(arg)) {
					out = append(out, a.resolve(ref{e: arg, p: r.p})...)
				}
			}

			return out
		}
	case *ast.Ident:
		if v, ok := info.Uses[e].(*types.Var); ok {
			return a.resolveVar(v)
		}
	case *ast.SelectorExpr:
		if sel := info.Selections[e]; sel != nil {
			// a field of a command or flag is that value's own (as in
			// append(cmd.Commands, …)); a field of anything else is followed
			// like a variable; a method value is not followed
			if field, ok := sel.Obj().(*types.Var); ok && sel.Kind() == types.FieldVal && !frameworkField(sel) {
				return a.resolveVar(field.Origin())
			}

			return nil
		}

		if v, ok := info.Uses[e.Sel].(*types.Var); ok {
			return a.resolveVar(v) // a package-level variable of another package
		}
	}

	return nil
}

func (a *analyzer) resolveVar(v *types.Var) []*site {
	return a.cached(v, func() []*site {
		var out []*site
		for _, val := range a.values[v] {
			out = append(out, a.resolve(val)...)
		}

		return out
	})
}

// cached memoizes resolution by key and cuts cycles (a variable assigned from
// itself, mutually recursive constructors): a key being resolved resolves to
// nothing further.
func (a *analyzer) cached(key any, f func() []*site) []*site {
	if out, ok := a.memo[key]; ok {
		return out
	}

	if a.busy[key] {
		return nil
	}

	a.busy[key] = true
	out := dedupe(f())
	delete(a.busy, key)
	a.memo[key] = out
	return out
}

func dedupe(in []*site) []*site {
	seen := map[int]bool{}
	out := in[:0]
	for _, s := range in {
		if !seen[s.id] {
			seen[s.id] = true
			out = append(out, s)
		}
	}

	return out
}

// roots returns the command trees: every site no other site holds as a
// child, largest first, since the program's real root is the one holding
// most commands, wherever it is built.
func (a *analyzer) roots() []*tree.Node {
	type top struct {
		n    *tree.Node
		size int
		pos  token.Position
	}
	var tops []top
	for _, s := range a.sites {
		// a command a library builds but this module never mounts is not
		// part of this program
		if s.kind != "command" || s.isChild || s.p.Module == nil || !s.p.Module.Main {
			continue
		}

		n := a.node(s, map[int]bool{})
		n.Badges = append([]string{s.fw.label}, n.Badges...)
		tops = append(tops, top{n, countCommands(n), a.fset.Position(s.pos)})
	}

	sort.SliceStable(tops, func(i, j int) bool {
		if tops[i].size != tops[j].size {
			return tops[i].size > tops[j].size
		}

		if tops[i].pos.Filename != tops[j].pos.Filename {
			return tops[i].pos.Filename < tops[j].pos.Filename
		}

		return tops[i].pos.Offset < tops[j].pos.Offset
	})
	out := make([]*tree.Node, 0, len(tops))
	for _, t := range tops {
		out = append(out, t.n)
	}

	return out
}

func countCommands(n *tree.Node) int {
	c := 0
	if n.Kind == "command" {
		c = 1
	}

	for _, ch := range n.Children {
		c += countCommands(ch)
	}

	return c
}

func (a *analyzer) node(s *site, path map[int]bool) *tree.Node {
	n := &tree.Node{
		Label: a.name(s),
		Kind:  "command",
		Loc:   tree.At(a.fset, s.pos),
		Pkg:   s.p.Types.Name(),
	}
	if path[s.id] {
		n.Kind = "cycle"
		n.Label += " ↺"
		return n
	}

	path[s.id] = true
	defer delete(path, s.id)

	if desc, ok := a.str(s, s.fw.desc); ok {
		n.Detail = desc
	}

	if aliases := a.strs(s, "Aliases"); len(aliases) > 0 {
		n.Label += " (" + strings.Join(aliases, ", ") + ")"
	}

	if r, ok := last(s.set["Hidden"]); ok {
		if tv := r.p.TypesInfo.Types[r.e]; tv.Value != nil && tv.Value.Kind() == constant.Bool && constant.BoolVal(tv.Value) {
			n.Badges = append(n.Badges, "hidden")
		}
	}

	if dep, ok := a.str(s, "Deprecated"); ok && dep != "" {
		n.Badges = append(n.Badges, "deprecated")
	}

	for _, field := range s.fw.handlers {
		if r, ok := last(s.set[field]); ok {
			n.Children = append(n.Children, a.handler(r))
			break
		}
	}

	n.Doc = a.commandDoc(s)
	for _, c := range s.children {
		n.Children = append(n.Children, a.node(c, path))
	}

	for _, r := range s.unresolved {
		n.Children = append(n.Children, &tree.Node{
			Label:  types.ExprString(r.e),
			Kind:   "unresolved",
			Detail: "subcommands wayfinder could not follow",
			Loc:    tree.At(a.fset, r.e.Pos()),
		})
	}

	// the flags last: learning a program, its subcommands come first
	if flags := a.flagsNode(s); flags != nil {
		n.Children = append(n.Children, flags)
	}

	return n
}

// name is the command's name: its value where the source fixes it, else the
// expression that computes it.
func (a *analyzer) name(s *site) string {
	r, ok := last(s.set[s.fw.name])
	if !ok {
		return "(unnamed)"
	}

	vals, ok := a.strValues(r, 0)
	if !ok {
		return types.ExprString(r.e)
	}

	if s.fw.nameIsUse {
		for i, v := range vals {
			if j := strings.IndexByte(v, ' '); j >= 0 {
				vals[i] = v[:j]
			}
		}
	}

	if name := oneOf(vals); name != "" {
		return name
	}

	return "(unnamed)"
}

func (a *analyzer) str(s *site, field string) (string, bool) {
	r, ok := last(s.set[field])
	if !ok {
		return "", false
	}

	if vals, ok := a.strValues(r, 0); ok {
		return oneOf(vals), true
	}

	return types.ExprString(r.e), true
}

// oneOf shows a value, or the set of values one literal takes when it is
// built once per call of a helper with different arguments.
func oneOf(vals []string) string {
	if len(vals) == 1 {
		return vals[0]
	}

	return "{" + strings.Join(vals, ", ") + "}"
}

// maxValues bounds how many values a computed string may take before the
// analysis gives up and shows the expression instead.
const maxValues = 16

// strValues evaluates a string expression from the source alone: constants,
// variables and parameters with constant values, constant indexes into
// literal slices, and concatenations of those.
func (a *analyzer) strValues(r ref, depth int) ([]string, bool) {
	if depth > 8 {
		return nil, false
	}

	if r.v != nil {
		return a.varStrValues(r.v, depth)
	}

	info := r.p.TypesInfo
	if tv := info.Types[r.e]; tv.Value != nil && tv.Value.Kind() == constant.String {
		return []string{constant.StringVal(tv.Value)}, true
	}

	switch e := ast.Unparen(r.e).(type) {
	case *ast.Ident:
		if v, ok := info.Uses[e].(*types.Var); ok {
			return a.varStrValues(v, depth)
		}
	case *ast.SelectorExpr:
		if info.Selections[e] == nil {
			if v, ok := info.Uses[e.Sel].(*types.Var); ok {
				return a.varStrValues(v, depth)
			}
		}
	case *ast.BinaryExpr:
		if e.Op != token.ADD {
			break
		}

		left, ok1 := a.strValues(ref{e: e.X, p: r.p}, depth+1)
		right, ok2 := a.strValues(ref{e: e.Y, p: r.p}, depth+1)
		if !ok1 || !ok2 || len(left)*len(right) > maxValues {
			break
		}

		var out []string
		for _, l := range left {
			for _, rr := range right {
				out = append(out, l+rr)
			}
		}

		return uniq(out), true
	case *ast.IndexExpr:
		idx := info.Types[e.Index]
		if idx.Value == nil || idx.Value.Kind() != constant.Int {
			break
		}

		i, ok := constant.Int64Val(idx.Value)
		if !ok {
			break
		}

		var out []string
		for _, lit := range a.literals(ref{e: e.X, p: r.p}, depth+1) {
			if int(i) >= len(lit.e.(*ast.CompositeLit).Elts) {
				return nil, false
			}

			vals, ok := a.strValues(ref{e: lit.e.(*ast.CompositeLit).Elts[i], p: lit.p}, depth+1)
			if !ok {
				return nil, false
			}

			out = append(out, vals...)
		}

		if len(out) > 0 {
			return uniq(out), true
		}
	}

	return nil, false
}

func (a *analyzer) varStrValues(v *types.Var, depth int) ([]string, bool) {
	if b, ok := a.bind[v]; ok {
		return a.strValues(b, depth+1)
	}

	refs := a.values[v]
	if len(refs) == 0 {
		return nil, false
	}

	var out []string
	for _, val := range refs {
		vals, ok := a.strValues(val, depth+1)
		if !ok {
			return nil, false
		}

		out = append(out, vals...)
	}

	out = uniq(out)
	return out, len(out) <= maxValues
}

// literals returns the composite literals a slice-valued expression is
// given by, following variables.
func (a *analyzer) literals(r ref, depth int) []ref {
	if depth > 8 {
		return nil
	}

	info := r.p.TypesInfo
	switch e := ast.Unparen(r.e).(type) {
	case *ast.CompositeLit:
		return []ref{{e: e, p: r.p}}
	case *ast.Ident, *ast.SelectorExpr:
		var v *types.Var
		if id, ok := e.(*ast.Ident); ok {
			v, _ = info.Uses[id].(*types.Var)
		} else if sel := e.(*ast.SelectorExpr); info.Selections[sel] == nil {
			v, _ = info.Uses[sel.Sel].(*types.Var)
		}

		var out []ref
		if v != nil {
			for _, val := range a.values[v] {
				out = append(out, a.literals(val, depth+1)...)
			}
		}

		return out
	}

	return nil
}

func uniq(in []string) []string {
	seen := map[string]bool{}
	out := in[:0]
	for _, s := range in {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}

	return out
}

func (a *analyzer) strs(s *site, field string) []string {
	r, ok := last(s.set[field])
	if !ok {
		return nil
	}

	lit, ok := ast.Unparen(r.e).(*ast.CompositeLit)
	if !ok {
		return nil
	}

	var out []string
	for _, el := range lit.Elts {
		if tv := r.p.TypesInfo.Types[el]; tv.Value != nil && tv.Value.Kind() == constant.String {
			out = append(out, constant.StringVal(tv.Value))
		}
	}

	return out
}

// handler describes what a command runs, pointing at the function to read.
func (a *analyzer) handler(r ref) *tree.Node {
	info := r.p.TypesInfo
	n := &tree.Node{Kind: "handler", Label: types.ExprString(r.e), Loc: tree.At(a.fset, r.e.Pos())}
	switch e := ast.Unparen(r.e).(type) {
	case *ast.Ident, *ast.SelectorExpr:
		if fn := funcOf(info, e); fn != nil {
			n.Label = qualified(fn)
			n.Loc = tree.At(a.fset, fn.Pos())
			n.Sig = funcs.Short(fn.Type().(*types.Signature))
		}
	case *ast.FuncLit:
		// The common adapter: a literal that only calls the real handler.
		// Point at the real one; the literal itself says nothing.
		n.Label = "func literal"
		if call := soleCall(e); call != nil {
			if fn := typeutil.StaticCallee(info, call); fn != nil {
				n.Label = "func literal → " + qualified(fn)
				n.Loc = tree.At(a.fset, fn.Pos())
				n.Sig = funcs.Short(fn.Type().(*types.Signature))
			}
		}
	case *ast.CallExpr:
		if fn := typeutil.StaticCallee(info, e); fn != nil {
			n.Loc = tree.At(a.fset, fn.Pos())
		}
	}

	return n
}

func funcOf(info *types.Info, e ast.Expr) *types.Func {
	switch e := e.(type) {
	case *ast.Ident:
		fn, _ := info.Uses[e].(*types.Func)
		return fn
	case *ast.SelectorExpr:
		if sel := info.Selections[e]; sel != nil {
			fn, _ := sel.Obj().(*types.Func)
			return fn
		}

		fn, _ := info.Uses[e.Sel].(*types.Func)
		return fn
	}

	return nil
}

// soleCall returns the call a function literal consists of, if that is all
// it does: `func(…) { return f(…) }` or `func(…) { f(…) }`.
func soleCall(lit *ast.FuncLit) *ast.CallExpr {
	if len(lit.Body.List) != 1 {
		return nil
	}

	switch st := lit.Body.List[0].(type) {
	case *ast.ReturnStmt:
		if len(st.Results) == 1 {
			call, _ := ast.Unparen(st.Results[0]).(*ast.CallExpr)
			return call
		}
	case *ast.ExprStmt:
		call, _ := ast.Unparen(st.X).(*ast.CallExpr)
		return call
	}

	return nil
}

func qualified(fn *types.Func) string {
	sig := fn.Type().(*types.Signature)
	if recv := sig.Recv(); recv != nil {
		return "(" + types.TypeString(recv.Type(), types.RelativeTo(fn.Pkg())) + ")." + fn.Name()
	}

	if fn.Pkg() != nil {
		return fn.Pkg().Name() + "." + fn.Name()
	}

	return fn.Name()
}

func last(rs []ref) (ref, bool) {
	if len(rs) == 0 {
		return ref{}, false
	}

	return rs[len(rs)-1], true
}
