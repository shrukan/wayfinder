// Package funcs describes Go functions for the viewer: a short signature to
// scan in a list of calls, the full one, and every object a function works
// with, grouped by kind.
//
// Only the packages of the files asked about are type-checked from source;
// everything they depend on comes from export data.
package funcs

import (
	"context"
	"fmt"
	"go/ast"
	"go/token"
	"go/types"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"

	"golang.org/x/tools/go/packages"

	"github.com/shrukan/wayfinder/internal/golist"
	"github.com/shrukan/wayfinder/internal/tree"
)

// Position names a function by a line of its declaration, as the viewer
// knows it: where its name is.
type Position struct {
	File string
	Line int
}

// ParsePosition reads "file:line".
func ParsePosition(s string) (Position, error) {
	i := strings.LastIndexByte(s, ':')
	if i < 0 {
		return Position{}, fmt.Errorf("%q is not file:line", s)
	}

	line, err := strconv.Atoi(s[i+1:])
	if err != nil {
		return Position{}, fmt.Errorf("%q is not file:line", s)
	}

	file, err := filepath.Abs(s[:i])
	if err != nil {
		return Position{}, err
	}

	return Position{File: file, Line: line}, nil
}

// Func is what the viewer gets for one position.
type Func struct {
	File      string     `json:"file"`
	Line      int        `json:"line"`
	Name      string     `json:"name,omitempty"`
	Short     string     `json:"short,omitempty"`     // (store.Store, io.Writer) error
	Signature string     `json:"signature,omitempty"` // func put(s store.Store, w io.Writer) error
	Objects   *tree.Node `json:"objects,omitempty"`
	Error     string     `json:"error,omitempty"`
}

// Doc is the document the `func` subcommand prints.
type Doc struct {
	View   string `json:"view"`
	Module string `json:"module"`
	Funcs  []Func `json:"funcs"`
}

// Load describes the functions declared at positions, in the module that
// contains dir.
func Load(ctx context.Context, dir string, positions []Position) (*Doc, error) {
	root, err := golist.ModuleRoot(ctx, dir)
	if err != nil {
		return nil, err
	}

	module := modulePath(root)
	doc := &Doc{View: "func", Module: module, Funcs: []Func{}}
	if len(positions) == 0 {
		return doc, nil
	}

	seen := map[string]bool{}
	var patterns []string
	for _, p := range positions {
		if !seen[p.File] {
			seen[p.File] = true
			patterns = append(patterns, "file="+p.File)
		}
	}

	cfg := &packages.Config{
		Context: ctx,
		Dir:     root,
		Mode: packages.NeedName | packages.NeedFiles | packages.NeedCompiledGoFiles | packages.NeedSyntax |
			packages.NeedTypes | packages.NeedTypesInfo | packages.NeedImports,
	}
	pkgs, err := packages.Load(cfg, patterns...)
	if err != nil {
		return nil, fmt.Errorf("load packages: %w", err)
	}

	type located struct {
		p *packages.Package
		f *ast.File
	}
	files := map[string]located{}
	for _, p := range pkgs {
		for _, f := range p.Syntax {
			files[p.Fset.Position(f.Pos()).Filename] = located{p, f}
		}
	}

	for _, pos := range positions {
		out := Func{File: pos.File, Line: pos.Line}
		loc, ok := files[pos.File]
		if !ok {
			out.Error = "no package of this module holds " + pos.File
			doc.Funcs = append(doc.Funcs, out)
			continue
		}

		decl := declAt(loc.p.Fset, loc.f, pos.Line)
		if decl == nil {
			out.Error = fmt.Sprintf("no function is declared at %s:%d", filepath.Base(pos.File), pos.Line)
			doc.Funcs = append(doc.Funcs, out)
			continue
		}

		d := describer{p: loc.p, module: module}
		d.describe(decl, &out)
		doc.Funcs = append(doc.Funcs, out)
	}

	return doc, nil
}

// modulePath reads the module line of root's go.mod.
func modulePath(root string) string {
	data, err := os.ReadFile(filepath.Join(root, "go.mod"))
	if err != nil {
		return ""
	}

	for _, line := range strings.Split(string(data), "\n") {
		if rest, ok := strings.CutPrefix(strings.TrimSpace(line), "module "); ok {
			return strings.Trim(strings.TrimSpace(rest), `"`)
		}
	}

	return ""
}

// declAt finds the function whose name is on line, else the one whose
// declaration spans it.
func declAt(fset *token.FileSet, f *ast.File, line int) *ast.FuncDecl {
	var spanning *ast.FuncDecl
	for _, d := range f.Decls {
		fd, ok := d.(*ast.FuncDecl)
		if !ok {
			continue
		}

		if fset.Position(fd.Name.Pos()).Line == line {
			return fd
		}

		if fset.Position(fd.Pos()).Line <= line && line <= fset.Position(fd.End()).Line {
			spanning = fd
		}
	}

	return spanning
}

// Short is a signature to scan: parameter and result types only, each
// qualified by its package name. Signatures are read side by side in a list
// of calls from different packages, where Config next to env.Config would be
// one type under two names.
func Short(sig *types.Signature) string {
	q := func(p *types.Package) string { return p.Name() }
	var params []string
	for i := 0; i < sig.Params().Len(); i++ {
		t := sig.Params().At(i).Type()
		if sig.Variadic() && i == sig.Params().Len()-1 {
			if s, ok := t.(*types.Slice); ok {
				params = append(params, "..."+brief(s.Elem(), q))
				continue
			}
		}

		params = append(params, brief(t, q))
	}

	out := "(" + strings.Join(params, ", ") + ")"
	switch n := sig.Results().Len(); {
	case n == 1:
		out += " " + brief(sig.Results().At(0).Type(), q)
	case n > 1:
		var results []string
		for i := 0; i < n; i++ {
			results = append(results, brief(sig.Results().At(i).Type(), q))
		}

		out += " (" + strings.Join(results, ", ") + ")"
	}

	return out
}

func qualifier(pkg *types.Package) types.Qualifier {
	return func(p *types.Package) string {
		if p == pkg {
			return ""
		}

		return p.Name()
	}
}

// brief writes a type, folding a function type to func(…): its own
// signature would drown the one around it.
func brief(t types.Type, q types.Qualifier) string {
	if _, ok := t.Underlying().(*types.Signature); ok {
		if _, named := t.(*types.Named); !named {
			return "func(…)"
		}
	}

	return types.TypeString(t, q)
}

type describer struct {
	p      *packages.Package
	module string
}

func (d describer) inModule(pkg *types.Package) bool {
	if pkg == nil || d.module == "" {
		return false
	}

	return pkg.Path() == d.module || strings.HasPrefix(pkg.Path(), d.module+"/")
}

func (d describer) at(pos token.Pos) *tree.Loc { return tree.At(d.p.Fset, pos) }

func (d describer) describe(decl *ast.FuncDecl, out *Func) {
	info := d.p.TypesInfo
	fn, _ := info.Defs[decl.Name].(*types.Func)
	if fn == nil {
		out.Error = "no type information for " + decl.Name.Name
		return
	}

	sig := fn.Type().(*types.Signature)
	q := qualifier(d.p.Types)
	out.Name = fn.Name()
	out.Short = Short(sig)
	recv := ""
	if r := sig.Recv(); r != nil {
		recv = "(" + strings.TrimSpace(r.Name()+" "+types.TypeString(r.Type(), q)) + ") "
	}

	out.Signature = "func " + recv + fn.Name() + strings.TrimPrefix(types.TypeString(sig, q), "func")
	out.Objects = d.objects(decl)
}

// objects lists what a function works with, by kind. Calls are left to the
// call tree; a function used as a value (passed or stored, not called) is
// listed, since the call tree cannot see it.
func (d describer) objects(decl *ast.FuncDecl) *tree.Node {
	info := d.p.TypesInfo
	q := qualifier(d.p.Types)

	uses := map[types.Object]int{}
	called := map[*ast.Ident]bool{}
	ast.Inspect(decl, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.CallExpr:
			switch f := ast.Unparen(n.Fun).(type) {
			case *ast.Ident:
				called[f] = true
			case *ast.SelectorExpr:
				called[f.Sel] = true
			case *ast.IndexExpr: // a call of a generic function
				if id, ok := f.X.(*ast.Ident); ok {
					called[id] = true
				} else if sel, ok := f.X.(*ast.SelectorExpr); ok {
					called[sel.Sel] = true
				}
			}
		case *ast.Ident:
			if obj := info.Uses[n]; obj != nil {
				uses[obj]++
			}
		}

		return true
	})
	usesBadge := func(obj types.Object) []string {
		if n := uses[obj]; n > 0 {
			return []string{"used ×" + strconv.Itoa(n)}
		}

		return []string{"unused"}
	}

	var params, results, locals []*tree.Node
	declared := map[types.Object]bool{}
	// the module's types each declared variable brings in, by variable name
	via := map[*types.TypeName][]string{}
	note := func(name string, t types.Type) {
		namedIn(t, func(tn *types.TypeName) {
			if d.inModule(tn.Pkg()) && !contains(via[tn], name) {
				via[tn] = append(via[tn], name)
			}
		}, 0)
	}
	fieldVars := func(list *ast.FieldList, kind string, recv bool) []*tree.Node {
		var out []*tree.Node
		if list == nil {
			return nil
		}

		for _, field := range list.List {
			if len(field.Names) == 0 {
				// an unnamed result or parameter: its type is all there is
				t := info.TypeOf(field.Type)
				out = append(out, &tree.Node{Label: types.TypeString(t, q), Kind: kind, Loc: d.at(field.Type.Pos())})
				continue
			}

			for _, name := range field.Names {
				obj := info.Defs[name]
				if obj == nil {
					continue
				}

				declared[obj] = true
				note(name.Name, obj.Type())
				n := &tree.Node{
					Label:  strings.TrimSpace(name.Name + " " + types.TypeString(obj.Type(), q)),
					Kind:   kind,
					Loc:    d.at(name.Pos()),
					Badges: usesBadge(obj),
				}
				if recv {
					n.Badges = append([]string{"receiver"}, n.Badges...)
				}

				out = append(out, n)
			}
		}

		return out
	}
	params = append(fieldVars(decl.Recv, "param", true), fieldVars(decl.Type.Params, "param", false)...)
	results = fieldVars(decl.Type.Results, "result", false)

	if decl.Body != nil {
		ast.Inspect(decl.Body, func(n ast.Node) bool {
			id, ok := n.(*ast.Ident)
			if !ok || id.Name == "_" {
				return true
			}

			obj := info.Defs[id]
			switch o := obj.(type) {
			case *types.Var:
				if o.IsField() {
					return true
				}
			case *types.Const, *types.TypeName:
			default:
				return true
			}

			declared[obj] = true
			if _, isVar := obj.(*types.Var); isVar {
				note(id.Name, obj.Type())
			}

			locals = append(locals, &tree.Node{
				Label:  id.Name + " " + types.TypeString(obj.Type(), q),
				Kind:   "local",
				Loc:    d.at(id.Pos()),
				Badges: usesBadge(obj),
			})
			return true
		})
	}

	// what the function refers to from outside itself: types, package-level
	// variables and constants, and functions used as values
	var typeNodes, varNodes, funcNodes []*tree.Node
	outside := map[types.Object]bool{}
	seenFuncValue := map[types.Object]bool{}
	ast.Inspect(decl, func(n ast.Node) bool {
		id, ok := n.(*ast.Ident)
		if !ok {
			return true
		}

		obj := info.Uses[id]
		if obj == nil || declared[obj] || obj.Pkg() == nil {
			return true // universe objects: error, string, len, …
		}

		switch o := obj.(type) {
		case *types.TypeName:
			if _, isParam := o.Type().(*types.TypeParam); isParam {
				return true
			}
		case *types.Var:
			if o.IsField() || o.Parent() != o.Pkg().Scope() {
				return true
			}
		case *types.Const:
			if o.Parent() != o.Pkg().Scope() {
				return true
			}
		case *types.Func:
			if called[id] || seenFuncValue[obj] {
				return true
			}
		default:
			return true
		}

		if !d.inModule(obj.Pkg()) {
			outside[obj] = true
			return true
		}

		label := qualified(obj, q)
		switch o := obj.(type) {
		case *types.TypeName:
			if !containsLabel(typeNodes, label) {
				typeNodes = append(typeNodes, &tree.Node{Label: label, Kind: "type", Detail: TypeKind(o), Loc: d.at(o.Pos()), Badges: usesBadge(o)})
			}
		case *types.Var, *types.Const:
			if !containsLabel(varNodes, label) {
				kind := "var"
				if _, isConst := o.(*types.Const); isConst {
					kind = "const"
				}

				varNodes = append(varNodes, &tree.Node{Label: label, Kind: kind, Detail: types.TypeString(o.Type(), q), Loc: d.at(o.Pos()), Badges: usesBadge(o)})
			}
		case *types.Func:
			seenFuncValue[obj] = true
			funcNodes = append(funcNodes, &tree.Node{Label: label, Kind: "funcval", Detail: "used as a value, not called here", Loc: d.at(o.Pos())})
		}

		return true
	})
	// types the code never names but works with all the same, through its
	// parameters, results and locals: a struct returned by a call and held in
	// a local is as much part of the function as one it spells out
	for tn, names := range via {
		label := qualified(tn, q)
		if containsLabel(typeNodes, label) {
			continue
		}

		shown := names
		if len(shown) > 3 {
			shown = append(append([]string{}, shown[:3]...), "…")
		}

		typeNodes = append(typeNodes, &tree.Node{
			Label:  label,
			Kind:   "type",
			Detail: TypeKind(tn),
			Loc:    d.at(tn.Pos()),
			Badges: []string{"via " + strings.Join(shown, ", ")},
		})
	}

	fieldNodes := d.fields(decl, outside)
	byLabel := func(ns []*tree.Node) {
		sort.SliceStable(ns, func(i, j int) bool { return ns[i].Label < ns[j].Label })
	}
	byLabel(typeNodes)
	byLabel(varNodes)

	root := &tree.Node{Kind: "objects"}
	count := 0
	group := func(label string, ns []*tree.Node) {
		if len(ns) == 0 {
			return
		}

		count += len(ns)
		root.Children = append(root.Children, &tree.Node{
			Label:    fmt.Sprintf("%s (%d)", label, len(ns)),
			Kind:     "group",
			Children: ns,
		})
	}
	group("parameters", params)
	group("results", results)
	group("locals", locals)
	group("fields", fieldNodes)
	group("types", typeNodes)
	group("package vars", varNodes)
	group("func values", funcNodes)
	if n := len(outside); n > 0 {
		root.Children = append(root.Children, &tree.Node{
			Label: fmt.Sprintf("%d object%s from the stdlib and other modules", n, plural(n)),
			Kind:  "outside",
		})
	}

	root.Label = fmt.Sprintf("objects (%d)", count)
	return root
}

// fields lists the struct fields of the module a function reads or writes:
// through a selector (cfg.Addr), or set in a struct literal
// (store.Options{Sync: …}), which is a write, as are assignments and ++.
// Fields of other modules' types go to outside.
func (d describer) fields(decl *ast.FuncDecl, outside map[types.Object]bool) []*tree.Node {
	if decl.Body == nil {
		return nil
	}

	info := d.p.TypesInfo
	q := qualifier(d.p.Types)
	type use struct {
		node          *tree.Node
		reads, writes int
	}
	uses := map[string]*use{}
	written := map[*ast.SelectorExpr]bool{}
	add := func(label string, owner types.Type, field *types.Var, write bool) {
		if !d.inModule(field.Pkg()) {
			outside[field] = true
			return
		}

		u := uses[label]
		if u == nil {
			n := &tree.Node{Label: shorten(label, 48), Kind: "field", Loc: d.at(field.Pos())}
			if owner != nil {
				n.Detail = types.TypeString(deref(owner), q)
			}

			u = &use{node: n}
			uses[label] = u
		}

		if write {
			u.writes++
		} else {
			u.reads++
		}
	}
	ast.Inspect(decl.Body, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.AssignStmt:
			for _, lhs := range n.Lhs {
				if sel, ok := ast.Unparen(lhs).(*ast.SelectorExpr); ok {
					written[sel] = true
				}
			}
		case *ast.IncDecStmt:
			if sel, ok := ast.Unparen(n.X).(*ast.SelectorExpr); ok {
				written[sel] = true
			}
		case *ast.CompositeLit:
			t := info.TypeOf(n)
			for _, el := range n.Elts {
				kv, ok := el.(*ast.KeyValueExpr)
				if !ok {
					continue
				}

				key, ok := kv.Key.(*ast.Ident)
				if !ok {
					continue
				}

				if f, ok := info.Uses[key].(*types.Var); ok && f.IsField() {
					add(types.TypeString(deref(t), q)+"."+f.Name(), t, f, true)
				}
			}
		case *ast.SelectorExpr:
			sel := info.Selections[n]
			if sel == nil || sel.Kind() != types.FieldVal {
				break
			}

			if f, ok := sel.Obj().(*types.Var); ok {
				add(types.ExprString(n.X)+"."+f.Name(), sel.Recv(), f, written[n])
			}
		}

		return true
	})
	var out []*tree.Node
	for _, u := range uses {
		if u.reads > 0 {
			u.node.Badges = append(u.node.Badges, "read ×"+strconv.Itoa(u.reads))
		}

		if u.writes > 0 {
			u.node.Badges = append(u.node.Badges, "write ×"+strconv.Itoa(u.writes))
		}

		out = append(out, u.node)
	}

	sort.Slice(out, func(i, j int) bool { return out[i].Label < out[j].Label })
	return out
}

func deref(t types.Type) types.Type {
	if p, ok := t.Underlying().(*types.Pointer); ok {
		return p.Elem()
	}

	return t
}

func shorten(s string, max int) string {
	if r := []rune(s); len(r) > max {
		return string(r[:max-1]) + "…"
	}

	return s
}

// namedIn calls f for each named type in t: t itself, and what pointers,
// slices, arrays, maps and channels hold, and type arguments.
func namedIn(t types.Type, f func(*types.TypeName), depth int) {
	if t == nil || depth > 6 {
		return
	}

	switch t := types.Unalias(t).(type) {
	case *types.Named:
		f(t.Obj())
		for i := 0; i < t.TypeArgs().Len(); i++ {
			namedIn(t.TypeArgs().At(i), f, depth+1)
		}
	case *types.Pointer:
		namedIn(t.Elem(), f, depth+1)
	case *types.Slice:
		namedIn(t.Elem(), f, depth+1)
	case *types.Array:
		namedIn(t.Elem(), f, depth+1)
	case *types.Chan:
		namedIn(t.Elem(), f, depth+1)
	case *types.Map:
		namedIn(t.Key(), f, depth+1)
		namedIn(t.Elem(), f, depth+1)
	}
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}

	return false
}

func qualified(obj types.Object, q types.Qualifier) string {
	if fn, ok := obj.(*types.Func); ok {
		if recv := fn.Type().(*types.Signature).Recv(); recv != nil {
			return "(" + types.TypeString(recv.Type(), q) + ")." + fn.Name()
		}
	}

	if prefix := q(obj.Pkg()); prefix != "" {
		return prefix + "." + obj.Name()
	}

	return obj.Name()
}

// TypeKind names what a type is: struct, interface, alias, or its
// underlying kind.
func TypeKind(tn *types.TypeName) string {
	if tn.IsAlias() {
		return "alias"
	}

	switch tn.Type().Underlying().(type) {
	case *types.Struct:
		return "struct"
	case *types.Interface:
		return "interface"
	case *types.Signature:
		return "func type"
	case *types.Map:
		return "map"
	case *types.Slice:
		return "slice"
	case *types.Basic:
		return types.TypeString(tn.Type().Underlying(), nil)
	}

	return ""
}

func containsLabel(ns []*tree.Node, label string) bool {
	for _, n := range ns {
		if n.Label == label {
			return true
		}
	}

	return false
}

func plural(n int) string {
	if n == 1 {
		return ""
	}

	return "s"
}
