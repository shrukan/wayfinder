// Package impact describes what the changes of a branch touch: the
// functions, types, variables and constants that changed since the branch left the default branch (the
// changes not committed yet included), the functions of the module that
// reach them through calls, the commands whose handlers reach them,
// the tests that do, and the changed functions no test reaches.
//
// Calls are followed as the type checker sees them, and through interfaces
// to every type of the module that implements them. What mentions a function
// without calling it, or a type, variable or constant, may reach it too.
package impact

import (
	"context"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"path/filepath"
	"sort"
	"strings"

	"golang.org/x/tools/go/packages"
	"golang.org/x/tools/go/types/typeutil"

	"github.com/shrukan/wayfinder/internal/cmds"
	"github.com/shrukan/wayfinder/internal/golist"
	"github.com/shrukan/wayfinder/internal/pkggraph"
	"github.com/shrukan/wayfinder/internal/pkgview"
	"github.com/shrukan/wayfinder/internal/tree"
)

// maxReached is how many reached functions are listed; beyond, a count.
const maxReached = 200

// noneFound qualifies the untested group: a test may still reach them in a
// way that is not followed.
const noneFound = "no test found that reaches them"

// fn is one function declared in the module, by where its name is; or,
// where decl says so, a type, variable or constant.
type fn struct {
	decl   string // "type", "var" or "const"; "" for a function
	key    string // file:line of the name
	name   string // Disk.Get
	pkg    string // the package's path relative to the module ("." for its root)
	loc    *tree.Loc
	method bool
	test   bool // a test, benchmark, fuzz test or example
	marks  []string
	start  int // the lines of the declaration
	end    int
	// a method that only returns or sets a field
	accessor bool
	old      *tree.Old // where it was, once deleted
}

// runs tells whether go test runs f without being asked for benchmarks.
func (f *fn) runs() bool {
	return f.test && !strings.HasPrefix(f.name, "Benchmark")
}

type graph struct {
	fns map[string]*fn
	// declaration → what reaches it: true for a call, false for what may:
	// through an interface, or by using it
	callers map[string]map[string]bool
	files   map[string]bool // the Go files read
	embeds  []embed
}

// add records a call.
func (g *graph) add(callee, caller string) {
	if g.callers[callee] == nil {
		g.callers[callee] = map[string]bool{}
	}

	g.callers[callee][caller] = true
}

// may records that caller may reach callee, unless it is known to.
func (g *graph) may(callee, caller string) {
	if callee == caller || g.callers[callee][caller] {
		return
	}

	if g.callers[callee] == nil {
		g.callers[callee] = map[string]bool{}
	}

	g.callers[callee][caller] = false
}

// title is f's name, with what it is where it is not a function.
func (f *fn) title() string {
	if f.decl == "" {
		return f.name
	}

	return f.decl + " " + f.name
}

// analysis is what changed since a ref, in a module and its call graph;
// without a change in the module the graph is nil.
type analysis struct {
	root, module string
	since        *since
	files        int     // Go files of the module that changed
	others       []*file // the other files that did
	graph        *graph
	warnings     []string
	changed      []*changedFn
	deleted      []*changedFn
}

func analyze(ctx context.Context, dir, ref string) (*analysis, error) {
	root, err := golist.ModuleRoot(ctx, dir)
	if err != nil {
		return nil, err
	}

	pg, err := pkggraph.Load(ctx, root)
	if err != nil {
		return nil, err
	}

	topOut, err := git(ctx, root, "rev-parse", "--show-toplevel")
	if err != nil {
		return nil, err
	}

	top := strings.TrimSpace(topOut)
	changed, s, err := changes(ctx, top, ref)
	if err != nil {
		return nil, err
	}

	a := &analysis{root: root, module: pg.Module, since: s}
	for file := range changed {
		if strings.HasPrefix(file, root+string(filepath.Separator)) {
			a.graph, a.warnings, err = load(ctx, root, pg.Module)
			if err != nil {
				return nil, err
			}

			break
		}
	}

	code, others := sortFiles(changed, root, a.graph)
	a.files, a.others = len(code), others
	if a.graph != nil {
		a.changed, a.deleted = changedFns(ctx, a.graph, code, root, top, s.full)
	}

	return a, nil
}

// Load describes what the changes since ref touch, in the module that
// contains dir; ref "" is the default branch.
func Load(ctx context.Context, dir, ref string) (*tree.Doc, error) {
	a, err := analyze(ctx, dir, ref)
	if err != nil {
		return nil, err
	}

	out := &tree.Doc{View: "impact", Module: a.module, Roots: []*tree.Node{}, Warnings: a.warnings, Base: a.since.full}
	head := sinceNode(a.since, a.files, len(a.others))
	out.Roots = append(out.Roots, head)
	if a.files+len(a.others) == 0 {
		head.Label = fmt.Sprintf("no changes since %s (%s)", a.since.ref, a.since.base)
		return out, nil
	}

	if a.graph == nil {
		// all of them outside the module
		out.Roots = append(out.Roots, filesNode(a.others))
		return out, nil
	}

	out.Roots = append(out.Roots, describe(a, commandHandlers(ctx, a.root))...)
	return out, nil
}

func sinceNode(s *since, files, others int) *tree.Node {
	label := fmt.Sprintf("since %s at %s", s.ref, s.base)
	if s.commits > 0 {
		label += fmt.Sprintf(" · %d commit%s", s.commits, plural(s.commits))
	}

	label += fmt.Sprintf(" · %d Go file%s", files, plural(files))
	if others > 0 {
		label += fmt.Sprintf(" and %d other%s", others, plural(others))
	}

	label += " changed"
	return &tree.Node{Label: label, Kind: "outside"}
}

func plural(n int) string {
	if n == 1 {
		return ""
	}

	return "s"
}

// load type-checks the module with its tests and records every function
// and who calls it.
func load(ctx context.Context, root, module string) (*graph, []string, error) {
	cfg := &packages.Config{
		Context: ctx,
		Dir:     root,
		Tests:   true,
		Mode: packages.NeedName | packages.NeedFiles | packages.NeedCompiledGoFiles | packages.NeedSyntax |
			packages.NeedTypes | packages.NeedTypesInfo | packages.NeedImports,
	}
	pkgs, err := packages.Load(cfg, "./...")
	if err != nil {
		return nil, nil, fmt.Errorf("load packages: %w", err)
	}

	g := &graph{fns: map[string]*fn{}, callers: map[string]map[string]bool{}, files: map[string]bool{}}
	embedSeen := map[string]bool{}
	var warnings []string
	seenErr := map[string]bool{}
	through := &ifaces{calls: map[string]*ifaceCall{}}
	used := &uses{at: map[string]map[string]bool{}, owner: map[string]string{}, templates: map[string]map[string]bool{}}
	out := &outside{seen: map[string]bool{}}
	for _, p := range pkgs {
		for _, e := range p.Errors {
			if !seenErr[e.Error()] {
				seenErr[e.Error()] = true
				warnings = append(warnings, e.Error())
			}
		}

		// a .test package is the main go test writes, which names every test
		if p.TypesInfo == nil || strings.HasSuffix(p.PkgPath, ".test") {
			continue
		}

		through.declare(p)
		out.read(p, module)

		// read records what node, all or part of the declaration key, calls
		// and mentions
		read := func(node ast.Node, key string) {
			used.mention(p, module, node, key)
			ast.Inspect(node, func(n ast.Node) bool {
				call, ok := n.(*ast.CallExpr)
				if !ok {
					return true
				}

				through.call(p, call, key)
				callee := typeutil.StaticCallee(p.TypesInfo, call)
				if callee != nil && callee.Pkg() != nil && inside(callee.Pkg().Path(), module) {
					g.add(keyOf(p.Fset, callee.Origin().Pos()), key)
				}

				return true
			})
		}

		rel := relPkg(strings.TrimSuffix(p.PkgPath, "_test"), module)
		for _, f := range p.Syntax {
			g.files[p.Fset.Position(f.Package).Filename] = true
			for _, d := range f.Decls {
				if gd, ok := d.(*ast.GenDecl); ok {
					for _, e := range embeds(p, gd) {
						if !embedSeen[e.key] {
							embedSeen[e.key] = true
							g.embeds = append(g.embeds, e)
						}
					}
				}

				// a package's files come again in its test variant: the
				// first reading is enough, the calls are the same
				if fd, ok := d.(*ast.FuncDecl); ok {
					key := keyOf(p.Fset, fd.Name.Pos())
					if g.fns[key] == nil {
						g.fns[key] = newFn(p, fd, key, rel)
					}

					read(fd, key)
					continue
				}

				var before *fn
				for _, o := range newDecls(p, d, rel) {
					if g.fns[o.key] == nil {
						g.fns[o.key] = o.fn
					}

					for l := o.start; l <= o.end; l++ {
						used.owner[fmt.Sprintf("%s:%d", o.loc.File, l)] = o.key
					}

					// a constant may count on (iota) from the one above it,
					// or repeat it
					if before != nil && o.decl == "const" {
						g.may(before.key, o.key)
					}

					before = o.fn
					read(o.spec, o.key)
				}
			}
		}
	}

	used.connect(g)
	through.connect(g)
	out.connect(g, through.types, used.owner)
	startup(g)
	return g, warnings, nil
}

type decl struct {
	*fn
	spec ast.Spec
}

// newDecls are the types, variables and constants d declares.
func newDecls(p *packages.Package, d ast.Decl, rel string) []decl {
	gd, ok := d.(*ast.GenDecl)
	if !ok {
		return nil
	}

	var out []decl
	for _, spec := range gd.Specs {
		var name *ast.Ident
		switch spec := spec.(type) {
		case *ast.TypeSpec:
			name = spec.Name
		case *ast.ValueSpec:
			name = spec.Names[0]
		default:
			continue
		}

		out = append(out, decl{spec: spec, fn: &fn{
			key:   keyOf(p.Fset, name.Pos()),
			decl:  gd.Tok.String(),
			name:  name.Name,
			pkg:   rel,
			loc:   tree.At(p.Fset, name.Pos()),
			start: p.Fset.Position(spec.Pos()).Line,
			end:   p.Fset.Position(spec.End()).Line,
		}})
	}

	return out
}

func inside(path, module string) bool {
	return path == module || strings.HasPrefix(path, module+"/")
}

func relPkg(path, module string) string {
	if path == module {
		return "."
	}

	return strings.TrimPrefix(path, module+"/")
}

func keyOf(fset *token.FileSet, pos token.Pos) string {
	p := fset.Position(pos)
	return fmt.Sprintf("%s:%d", p.Filename, p.Line)
}

func newFn(p *packages.Package, fd *ast.FuncDecl, key, rel string) *fn {
	start := p.Fset.Position(fd.Pos())
	end := p.Fset.Position(fd.End())
	f := &fn{
		key:    key,
		name:   pkgview.FuncName(fd),
		pkg:    rel,
		loc:    tree.At(p.Fset, fd.Name.Pos()),
		method: fd.Recv != nil,
		start:  start.Line,
		end:    end.Line,

		accessor: isAccessor(fd),
	}
	if strings.HasSuffix(start.Filename, "_test.go") && fd.Recv == nil {
		f.test = isTest(fd.Name.Name)
	}

	if obj, ok := p.TypesInfo.Defs[fd.Name].(*types.Func); ok {
		f.marks = pkgview.Marks(fd, p.TypesInfo, obj)
	}

	return f
}

// what happened to a changed function
const (
	modified = "modified"
	added    = "new"
	removed  = "deleted"
)

type changedFn struct {
	*fn
	how string
	at  *tree.Loc // a modified one: its first changed line
}

// changedFns are the declarations the changed lines fall in, new or modified
// by whether the base had a function of that name in the file, and the
// functions of the base that are gone.
func changedFns(ctx context.Context, g *graph, files map[string]*change, root, top, base string) ([]*changedFn, []*changedFn) {
	byFile := map[string][]*fn{}
	for _, f := range g.fns {
		byFile[f.loc.File] = append(byFile[f.loc.File], f)
	}

	var out, gone []*changedFn
	for file, c := range files {
		before := map[string]*tree.Old{}
		if !c.added {
			before = declared(atBase(ctx, top, base, c.rel), file)
		}

		now := map[string]bool{}
		for _, f := range byFile[file] {
			now[f.title()] = true
			first := touched(c.lines, f.start, f.end)
			if !c.added && first == 0 {
				continue
			}

			if before[f.title()] == nil {
				out = append(out, &changedFn{fn: f, how: added})
				continue
			}

			out = append(out, &changedFn{fn: f, how: modified, at: &tree.Loc{File: file, Line: first, Col: 1}})
		}

		for name, old := range before {
			if !now[name] {
				rel, _ := filepath.Rel(root, filepath.Dir(file))
				gone = append(gone, &changedFn{fn: &fn{name: name, pkg: filepath.ToSlash(rel), key: file + ":" + name, old: old}, how: removed})
			}
		}
	}

	sortFns(out)
	sort.Slice(gone, func(i, j int) bool { return gone[i].key < gone[j].key })
	return out, gone
}

// touched is the first of lines between start and end, or 0.
func touched(lines map[int]bool, start, end int) int {
	for l := start; l <= end; l++ {
		if lines[l] {
			return l
		}
	}

	return 0
}

// declared is what a file declares and where, by title.
func declared(src []byte, file string) map[string]*tree.Old {
	if src == nil {
		return nil
	}

	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, "", src, parser.SkipObjectResolution)
	if err != nil {
		return nil
	}

	out := map[string]*tree.Old{}
	add := func(title string, n ast.Node) {
		out[title] = &tree.Old{File: file, Line: fset.Position(n.Pos()).Line, End: fset.Position(n.End()).Line}
	}

	for _, d := range f.Decls {
		if fd, ok := d.(*ast.FuncDecl); ok {
			add(pkgview.FuncName(fd), fd)
			continue
		}

		for _, spec := range d.(*ast.GenDecl).Specs {
			switch spec := spec.(type) {
			case *ast.TypeSpec:
				add("type "+spec.Name.Name, spec)
			case *ast.ValueSpec:
				add(d.(*ast.GenDecl).Tok.String()+" "+spec.Names[0].Name, spec)
			}
		}
	}

	return out
}

func sortFns[T interface{ get() *fn }](fs []T) {
	sort.Slice(fs, func(i, j int) bool {
		a, b := fs[i].get(), fs[j].get()
		if a.pkg != b.pkg {
			return a.pkg < b.pkg
		}

		if a.loc.File != b.loc.File {
			return a.loc.File < b.loc.File
		}

		return a.loc.Line < b.loc.Line
	})
}

func (c *changedFn) get() *fn { return c.fn }
func (f *fn) get() *fn        { return f }

// handler is a command and the function it runs.
type handler struct {
	path string // app run
	key  string
	loc  *tree.Loc
}

// commandHandlers are the module's commands with a handler, from the
// command tree; none where it has no CLI.
func commandHandlers(ctx context.Context, root string) []handler {
	doc, err := cmds.Load(ctx, root)
	if err != nil {
		return nil
	}

	var out []handler
	var walk func(n *tree.Node, path []string)
	walk = func(n *tree.Node, path []string) {
		if n.Kind != "command" {
			return
		}

		path = append(append([]string{}, path...), n.Label)
		for _, c := range n.Children {
			if c.Kind == "handler" && c.Loc != nil {
				out = append(out, handler{
					path: strings.Join(path, " "),
					key:  fmt.Sprintf("%s:%d", c.Loc.File, c.Loc.Line),
					loc:  c.Loc,
				})
			}

			walk(c, path)
		}
	}

	for _, r := range doc.Roots {
		walk(r, nil)
	}

	return out
}

// reach is what one changed function is reached from: every caller up the
// static call graph, each with the caller it was first reached through
// (towards the change).
func reach(g *graph, from string) map[string]string {
	next := map[string]string{from: ""}
	queue := []string{from}
	for len(queue) > 0 {
		k := queue[0]
		queue = queue[1:]
		callers := make([]string, 0, len(g.callers[k]))
		for c := range g.callers[k] {
			callers = append(callers, c)
		}

		sort.Strings(callers)
		for _, c := range callers {
			if _, ok := next[c]; !ok {
				next[c] = k
				queue = append(queue, c)
			}
		}
	}

	return next
}

// via is the way from a caller down to the change: run → Load → ModuleRoot,
// with ⇢ where it may reach it: through an interface, or by using it.
func via(g *graph, next map[string]string, from string) string {
	var b strings.Builder
	for k := from; k != ""; k = next[k] {
		f := g.fns[k]
		if f == nil {
			continue
		}

		b.WriteString(f.title())
		if to := next[k]; to != "" {
			if g.callers[to][k] {
				b.WriteString(" → ")
			} else {
				b.WriteString(" ⇢ ")
			}
		}
	}

	return b.String()
}

// reached is what the changes are reached from.
type reached struct {
	callers  map[string][]string // caller → the changes it reaches
	tests    map[string]string   // test → the way to the first change it reaches
	ways     map[string]string   // any function → the way to the first change it reaches
	untested []*fn               // the changed functions no test reaches
}

func (a *analysis) reached() *reached {
	g := a.graph
	changedKeys := map[string]bool{}
	for _, c := range a.changed {
		changedKeys[c.key] = true
	}

	r := &reached{callers: map[string][]string{}, tests: map[string]string{}, ways: map[string]string{}}
	// follow notes what reaches from, which stands for the change title; tail
	// is the rest of the way to it. It returns the tests.
	follow := func(from, title, tail string) []string {
		next := reach(g, from)
		var tests []string
		for k := range next {
			f := g.fns[k]
			if f == nil {
				continue
			}

			if r.ways[k] == "" {
				r.ways[k] = via(g, next, k) + tail
			}

			if f.runs() {
				tests = append(tests, k)
			}

			if f.test {
				r.tests[k] = r.ways[k]
			} else if k != from && f.decl == "" && !changedKeys[k] {
				r.callers[k] = append(r.callers[k], title)
			}
		}

		return tests
	}

	for _, c := range a.changed {
		if tests := follow(c.key, c.title(), ""); len(tests) == 0 && !c.test && c.decl == "" {
			r.untested = append(r.untested, c.fn)
		}
	}

	for _, f := range a.others {
		tests := map[string]bool{}
		switch f.kind {
		case embedded:
			var names []string
			for _, key := range f.vars {
				names = append(names, g.fns[key].title())
				for _, k := range follow(key, f.path, " ⇢ "+f.path) {
					tests[k] = true
				}
			}

			f.noteTests("embedded by "+strings.Join(names, ", "), len(tests))
		case testdata:
			// any test of the package may read it
			for k, fn := range g.fns {
				if fn.pkg == f.testPkg() && fn.runs() {
					tests[k] = true
					if r.tests[k] == "" {
						r.tests[k] = fn.name + " ⇢ " + f.path
					}
				}
			}

			f.noteTests("read by tests of "+f.testPkg(), len(tests))
		}
	}

	sortFns(r.untested)
	return r
}

func describe(a *analysis, handlers []handler) []*tree.Node {
	g, ch, deleted := a.graph, a.changed, a.deleted
	r := a.reached()
	reached, tests, untested := r.callers, r.tests, r.untested
	commands := map[string]string{} // command path → the way to a change
	cmdLoc := map[string]*tree.Loc{}
	for _, h := range handlers {
		if way := r.ways[h.key]; way != "" && commands[h.path] == "" {
			commands[h.path], cmdLoc[h.path] = way, h.loc
		}
	}

	var roots []*tree.Node
	changedNodes := make([]*tree.Node, 0, len(ch)+len(deleted))
	noTest := map[string]bool{}
	for _, f := range untested {
		noTest[f.key] = true
	}

	var all []*changedFn
	all = append(all, ch...)
	all = append(all, deleted...)
	for _, c := range all {
		n := fnNode(c.fn)
		n.Change = c.at
		n.Badges = append([]string{c.how}, n.Badges...)
		if noTest[c.key] {
			n.Badges = append(n.Badges, "untested")
		}

		changedNodes = append(changedNodes, n)
	}

	if len(all) > 0 {
		roots = append(roots, group("changed", changedNodes, all))
	}

	if len(a.others) > 0 {
		roots = append(roots, filesNode(a.others))
	}

	if len(reached) > 0 {
		var fs []*fn
		for k := range reached {
			fs = append(fs, g.fns[k])
		}

		sortFns(fs)
		more := 0
		if len(fs) > maxReached {
			more, fs = len(fs)-maxReached, fs[:maxReached]
		}

		nodes := make([]*tree.Node, 0, len(fs))
		for _, f := range fs {
			n := fnNode(f)
			n.Detail = "→ " + strings.Join(uniq(reached[f.key]), ", ")
			nodes = append(nodes, n)
		}

		gr := group("reaches", nodes, fs)
		if more > 0 {
			gr.Children = append(gr.Children, &tree.Node{Label: fmt.Sprintf("… and %d more", more), Kind: "outside"})
		}

		roots = append(roots, gr)
	}

	if len(commands) > 0 {
		paths := make([]string, 0, len(commands))
		for p := range commands {
			paths = append(paths, p)
		}

		sort.Strings(paths)
		g := &tree.Node{Label: fmt.Sprintf("commands (%d)", len(paths)), Kind: "group"}
		for _, p := range paths {
			g.Children = append(g.Children, &tree.Node{Label: p, Kind: "command", Detail: "via " + commands[p], Loc: cmdLoc[p]})
		}

		roots = append(roots, g)
	}

	if len(tests) > 0 {
		var fs []*fn
		for k := range tests {
			fs = append(fs, g.fns[k])
		}

		sortFns(fs)
		gr := &tree.Node{Label: fmt.Sprintf("tests (%d)", len(fs)), Kind: "group"}
		for _, f := range fs {
			n := fnNode(f)
			n.Detail = tests[f.key]
			gr.Children = append(gr.Children, n)
		}

		roots = append(roots, gr)
	}

	// what most wants a test first; the rest is there to know, not to fix
	warn := &tree.Node{Kind: "warnings", Detail: noneFound}
	info := &tree.Node{Kind: "info", Detail: "unexported functions, getters and setters; " + noneFound}
	for _, f := range untested {
		n := fnNode(f)
		if why := f.minor(); why != "" {
			n.Badges = append([]string{why}, n.Badges...)
			info.Children = append(info.Children, n)
		} else {
			warn.Children = append(warn.Children, n)
		}
	}

	if n := len(warn.Children); n > 0 {
		warn.Label = fmt.Sprintf("untested (%d)", n)
		roots = append(roots, warn)
	}

	if n := len(info.Children); n > 0 {
		info.Label = fmt.Sprintf("untested, minor (%d)", n)
		roots = append(roots, info)
	}

	return roots
}

func uniq(in []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, s := range in {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}

	return out
}

func fnNode(f *fn) *tree.Node {
	kind := "func"
	if f.method {
		kind = "method"
	}

	if f.decl != "" {
		kind = f.decl
	}

	n := &tree.Node{Label: f.name, Kind: kind, Loc: f.loc, Badges: append([]string{}, f.marks...), Old: f.old}
	if f.test {
		n.Badges = append(n.Badges, "test")
	}

	if f.loc == nil {
		// gone: only its old code can be shown
		n.Kind = "outside"
	}

	return n
}

// group gathers function entries under their packages.
func group[T interface{ get() *fn }](label string, nodes []*tree.Node, fs []T) *tree.Node {
	byPkg := map[string]*tree.Node{}
	var order []string
	for i, n := range nodes {
		pkg := fs[i].get().pkg
		if byPkg[pkg] == nil {
			byPkg[pkg] = &tree.Node{Label: pkg, Kind: "package"}
			order = append(order, pkg)
		}

		byPkg[pkg].Children = append(byPkg[pkg].Children, n)
	}

	sort.Strings(order)
	g := &tree.Node{Kind: "group"}
	total := 0
	for _, pkg := range order {
		p := byPkg[pkg]
		total += len(p.Children)
		p.Label = fmt.Sprintf("%s (%d)", pkg, len(p.Children))
		g.Children = append(g.Children, p)
	}

	what := "function"
	for _, f := range fs {
		if f.get().decl != "" {
			what = "declaration" // functions, types, variables, constants
		}
	}

	g.Label = fmt.Sprintf("%s (%d %s%s", label, total, what, plural(total))
	if len(order) > 1 {
		g.Label += fmt.Sprintf(" in %d packages", len(order))
	}

	g.Label += ")"
	return g
}
