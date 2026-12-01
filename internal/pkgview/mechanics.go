package pkgview

import (
	"fmt"
	"go/ast"
	"go/token"
	"go/types"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"golang.org/x/tools/go/types/typeutil"

	"github.com/shrukan/wayfinder/internal/funcs"
	"github.com/shrukan/wayfinder/internal/tree"
)

// How the package works inside: for every function it declares, what it
// calls in the package, how hard it is to follow and what it does to the
// world outside the program.

// complexAt is the cognitive complexity from which a function is marked
// (gocognit's usual limit).
const complexAt = 15

// maxSites is how many places of use are listed under an entry point.
const maxSites = 5

// maxDepth bounds the call tree of an entry point; below it, the viewer
// loads calls from gopls when asked.
const maxDepth = 8

type fnInfo struct {
	decl       *ast.FuncDecl
	obj        *types.Func
	file       *ast.File
	callees    []*types.Func // in the package, in body order, once each
	complexity int
	effects    []string
}

// index gathers what is known about every function of the package.
func (d *describer) index() {
	d.fns = map[*types.Func]*fnInfo{}
	for _, f := range d.p.Syntax {
		for _, decl := range f.Decls {
			fd, ok := decl.(*ast.FuncDecl)
			if !ok || fd.Body == nil {
				continue
			}

			obj, _ := d.p.TypesInfo.Defs[fd.Name].(*types.Func)
			if obj == nil {
				continue
			}

			info := &fnInfo{decl: fd, obj: obj, file: f}
			seen := map[*types.Func]bool{}
			ast.Inspect(fd.Body, func(n ast.Node) bool {
				call, ok := n.(*ast.CallExpr)
				if !ok {
					return true
				}

				callee := typeutil.StaticCallee(d.p.TypesInfo, call)
				if callee == nil || callee.Pkg() != d.p.Types {
					return true
				}

				callee = callee.Origin()
				if !seen[callee] && callee != obj {
					seen[callee] = true
					info.callees = append(info.callees, callee)
				}

				return true
			})
			info.complexity = cognitive(fd, d.p.TypesInfo, obj)
			info.effects = effects(fd, d.p.TypesInfo)
			d.fns[obj] = info
		}
	}
}

// fnName is how a function reads in a flat list: Disk.Get for a method.
func fnName(fd *ast.FuncDecl) string {
	if fd.Recv == nil || len(fd.Recv.List) == 0 {
		return fd.Name.Name
	}

	t := fd.Recv.List[0].Type
	for {
		switch x := t.(type) {
		case *ast.StarExpr:
			t = x.X
			continue
		case *ast.IndexExpr:
			t = x.X
			continue
		case *ast.IndexListExpr:
			t = x.X
			continue
		case *ast.Ident:
			return x.Name + "." + fd.Name.Name
		}

		return fd.Name.Name
	}
}

// marks are the badges that say how a function reads and what it does.
func marks(info *fnInfo) []string {
	var out []string
	if info.complexity >= complexAt {
		out = append(out, fmt.Sprintf("complex %d", info.complexity))
	}

	if len(info.effects) > 0 {
		out = append(out, "effects: "+strings.Join(info.effects, ", "))
	}

	return out
}

// Marks are the badges a function declared as fd gets in a package view,
// complex n and effects: …, for other views that list functions.
func Marks(fd *ast.FuncDecl, info *types.Info, self *types.Func) []string {
	return marks(&fnInfo{complexity: cognitive(fd, info, self), effects: effects(fd, info)})
}

// FuncName is how a function reads in a flat list: Disk.Get for a method.
func FuncName(fd *ast.FuncDecl) string { return fnName(fd) }

// fnNode is one function of the package as an entry of a list or a call.
func (d *describer) fnNode(info *fnInfo) *tree.Node {
	kind := "func"
	if info.decl.Recv != nil {
		kind = "method"
	}

	n := &tree.Node{
		Label:  fnName(info.decl),
		Kind:   kind,
		Sig:    funcs.Short(info.obj.Type().(*types.Signature)),
		Loc:    d.at(info.decl.Name.Pos()),
		Badges: marks(info),
	}
	if info.decl.Doc != nil {
		n.Detail = firstSentence(info.decl.Doc.Text())
	}

	return n
}

// callTree is what f calls inside the package, nested. A function is laid
// out once per tree; where it comes again it points up to that place.
func (d *describer) callTree(f *types.Func, expanded, path map[*types.Func]bool, depth int) []*tree.Node {
	info := d.fns[f]
	if info == nil {
		return nil
	}

	var out []*tree.Node
	for _, c := range info.callees {
		ci := d.fns[c]
		if ci == nil {
			continue
		}

		n := d.fnNode(ci)
		switch {
		case path[c]:
			n.Kind, n.Label, n.Sig, n.Badges = "cycle", n.Label+" ↺", "", nil
		case expanded[c]:
			n.Kind, n.Sig = "seen", ""
			n.Badges = []string{"↑ above"}
		case depth < maxDepth:
			expanded[c], path[c] = true, true
			n.Children = d.callTree(c, expanded, path, depth+1)
			delete(path, c)
		}

		out = append(out, n)
	}

	return out
}

// entryPoints are the exported functions and methods, each with the places
// the module uses it and what it calls inside the package.
func (d *describer) entryPoints() ([]*tree.Node, []int) {
	var nodes []*tree.Node
	var used []int
	for _, info := range d.sortedFns() {
		fd := info.decl
		if !fd.Name.IsExported() {
			continue
		}

		if fd.Recv != nil {
			if base := strings.SplitN(fnName(fd), ".", 2)[0]; !ast.IsExported(base) {
				continue
			}
		}

		n := d.fnNode(info)
		n.Badges = append(d.usesBadge(info.obj), n.Badges...)
		if sites := d.sitesNode(info.obj); sites != nil {
			n.Children = append(n.Children, sites)
		}

		n.Children = append(n.Children, d.callTree(info.obj,
			map[*types.Func]bool{info.obj: true}, map[*types.Func]bool{info.obj: true}, 1)...)
		nodes = append(nodes, n)
		used = append(used, d.used(info.obj))
	}

	return nodes, used
}

func (d *describer) sortedFns() []*fnInfo {
	out := make([]*fnInfo, 0, len(d.fns))
	for _, info := range d.fns {
		out = append(out, info)
	}

	// by file and line: token positions follow the order files were
	// parsed in, which go/packages does concurrently
	sort.Slice(out, func(i, j int) bool {
		a, b := d.p.Fset.Position(out[i].decl.Pos()), d.p.Fset.Position(out[j].decl.Pos())
		if a.Filename != b.Filename {
			return a.Filename < b.Filename
		}

		return a.Line < b.Line
	})
	return out
}

// sitesNode lists the places of the module that use obj, one per function.
func (d *describer) sitesNode(obj types.Object) *tree.Node {
	u := d.uses[obj]
	if u == nil || len(u.sites) == 0 {
		return nil
	}

	sites := append([]site(nil), u.sites...)
	sort.SliceStable(sites, func(i, j int) bool {
		if sites[i].pkg != sites[j].pkg {
			return sites[i].pkg < sites[j].pkg
		}

		if sites[i].pos.Filename != sites[j].pos.Filename {
			return sites[i].pos.Filename < sites[j].pos.Filename
		}

		return sites[i].pos.Line < sites[j].pos.Line
	})
	g := &tree.Node{Kind: "group"}
	seen := map[string]bool{}
	for _, s := range sites {
		label := s.pkg + "." + s.fn
		if s.fn == "" {
			label = s.pkg + " (package level)"
		}

		if seen[label] {
			continue
		}

		seen[label] = true
		if len(g.Children) < maxSites {
			g.Children = append(g.Children, &tree.Node{
				Label:  label,
				Kind:   "site",
				Detail: d.lineAt(s.pos),
				Loc:    &tree.Loc{File: s.pos.Filename, Line: s.pos.Line, Col: s.pos.Column},
			})
		}
	}

	if more := len(seen) - len(g.Children); more > 0 {
		g.Children = append(g.Children, &tree.Node{Label: fmt.Sprintf("%d more place%s", more, plural(more)), Kind: "outside"})
	}

	g.Label = fmt.Sprintf("used in (%d)", len(seen))
	return g
}

// lineAt is the source line at pos, trimmed, to show a use in place.
func (d *describer) lineAt(pos token.Position) string {
	lines, ok := d.lines[pos.Filename]
	if !ok {
		data, err := os.ReadFile(pos.Filename)
		if err == nil {
			lines = strings.Split(string(data), "\n")
		}

		d.lines[pos.Filename] = lines
	}

	if pos.Line < 1 || pos.Line > len(lines) {
		return ""
	}

	return shorten(strings.TrimSpace(lines[pos.Line-1]), 80)
}

// files lists the package's files, each with its doc and its types and
// functions in source order: in Go a file is often one mechanism.
func (d *describer) files() []*tree.Node {
	var out []*tree.Node
	syntax := append([]*ast.File(nil), d.p.Syntax...)
	sort.Slice(syntax, func(i, j int) bool {
		return d.p.Fset.Position(syntax[i].Pos()).Filename < d.p.Fset.Position(syntax[j].Pos()).Filename
	})
	for _, f := range syntax {
		tf := d.p.Fset.File(f.Pos())
		n := &tree.Node{
			Label:  filepath.Base(tf.Name()),
			Kind:   "file",
			Detail: fileDoc(f),
			Loc:    d.at(f.Name.Pos()),
			Badges: []string{fmt.Sprintf("%d lines", tf.LineCount())},
		}
		if ast.IsGenerated(f) {
			n.Badges = append(n.Badges, "generated")
		}

		complex := 0
		for _, decl := range f.Decls {
			switch decl := decl.(type) {
			case *ast.GenDecl:
				for _, spec := range decl.Specs {
					ts, ok := spec.(*ast.TypeSpec)
					if !ok {
						continue
					}

					tn, _ := d.p.TypesInfo.Defs[ts.Name].(*types.TypeName)
					if tn == nil {
						continue
					}

					n.Children = append(n.Children, &tree.Node{
						Label: ts.Name.Name, Kind: "type", Detail: funcs.TypeKind(tn), Loc: d.at(ts.Name.Pos()),
					})
				}
			case *ast.FuncDecl:
				obj, _ := d.p.TypesInfo.Defs[decl.Name].(*types.Func)
				if info := d.fns[obj]; info != nil {
					if info.complexity >= complexAt {
						complex++
					}

					n.Children = append(n.Children, d.fnNode(info))
				}
			}
		}

		if complex > 0 {
			n.Badges = append(n.Badges, fmt.Sprintf("%d complex", complex))
		}

		out = append(out, n)
	}

	return out
}

// fileDoc is what a file says about itself: the package's doc where it
// holds it, else the first comment above the package clause that is not a
// licence or a build line.
func fileDoc(f *ast.File) string {
	if f.Doc != nil {
		return firstSentence(f.Doc.Text())
	}

	for _, cg := range f.Comments {
		if cg.Pos() >= f.Package {
			break
		}

		text := strings.TrimSpace(cg.Text())
		if text == "" || strings.HasPrefix(text, "Copyright") || strings.HasPrefix(text, "Code generated") ||
			strings.HasPrefix(text, "SPDX") {
			continue
		}

		return firstSentence(text)
	}

	return ""
}

func firstSentence(text string) string {
	text = strings.Join(strings.Fields(text), " ")
	if i := strings.Index(text, ". "); i >= 0 {
		text = text[:i+1]
	}

	return text
}

// state lists the package-level variables its functions write, with who
// writes them, and its init functions: the state that persists between
// calls, which reading one function at a time does not show.
func (d *describer) state() []*tree.Node {
	writers := map[*types.Var][]string{}
	var order []*types.Var
	var inits []*tree.Node
	for _, info := range d.sortedFns() {
		name := fnName(info.decl)
		if info.decl.Recv == nil && info.decl.Name.Name == "init" {
			n := d.fnNode(info)
			n.Badges = append([]string{"runs at start"}, n.Badges...)
			inits = append(inits, n)
		}

		mark := func(e ast.Expr) {
			for {
				switch x := ast.Unparen(e).(type) {
				case *ast.SelectorExpr:
					e = x.X
					continue
				case *ast.IndexExpr:
					e = x.X
					continue
				case *ast.StarExpr:
					e = x.X
					continue
				case *ast.Ident:
					v, ok := d.p.TypesInfo.Uses[x].(*types.Var)
					if !ok || v.Pkg() != d.p.Types || v.Parent() != d.p.Types.Scope() {
						return
					}

					if _, ok := writers[v]; !ok {
						order = append(order, v)
					}

					if !contains(writers[v], name) {
						writers[v] = append(writers[v], name)
					}
				}

				return
			}
		}
		ast.Inspect(info.decl.Body, func(n ast.Node) bool {
			switch n := n.(type) {
			case *ast.AssignStmt:
				if n.Tok != token.DEFINE {
					for _, lhs := range n.Lhs {
						mark(lhs)
					}
				}
			case *ast.IncDecStmt:
				mark(n.X)
			}

			return true
		})
	}

	var out []*tree.Node
	for _, v := range order {
		ws := writers[v]
		shown := ws
		if len(shown) > 3 {
			shown = append(append([]string(nil), ws[:3]...), fmt.Sprintf("+%d", len(ws)-3))
		}

		out = append(out, &tree.Node{
			Label:  v.Name(),
			Kind:   "var",
			Detail: types.TypeString(v.Type(), d.q),
			Loc:    d.at(v.Pos()),
			Badges: []string{"written in " + strings.Join(shown, ", ")},
		})
	}

	return append(out, inits...)
}

func contains(ss []string, s string) bool {
	for _, x := range ss {
		if x == s {
			return true
		}
	}

	return false
}

// stats are the package's numbers: how central it is, how much it builds
// on, how much of it is API and how much of that the module uses, its size
// and how much of it is hard to follow.
func (d *describer) stats(importers, imports int) []string {
	exported, all, unused := 0, 0, 0
	count := func(obj types.Object) {
		all++
		if obj.Exported() {
			exported++
			if d.uses[obj] == nil {
				unused++
			}
		}
	}
	scope := d.p.Types.Scope()
	for _, name := range scope.Names() {
		obj := scope.Lookup(name)
		count(obj)
		if tn, ok := obj.(*types.TypeName); ok && tn.Exported() {
			if named, ok := tn.Type().(*types.Named); ok {
				for i := 0; i < named.NumMethods(); i++ {
					count(named.Method(i))
				}
			}
		}
	}

	lines, complex := 0, 0
	for _, f := range d.p.Syntax {
		lines += d.p.Fset.File(f.Pos()).LineCount()
	}

	for _, info := range d.fns {
		if info.complexity >= complexAt {
			complex++
		}
	}

	out := []string{
		fmt.Sprintf("%d file%s, %d lines", len(d.p.Syntax), plural(len(d.p.Syntax)), lines),
		fmt.Sprintf("imported by %d", importers),
		fmt.Sprintf("imports %d", imports),
	}
	if importers+imports > 0 {
		out = append(out, fmt.Sprintf("instability %.2f", float64(imports)/float64(importers+imports)))
	}

	out = append(out, fmt.Sprintf("API %d of %d", exported, all))
	if unused > 0 {
		out = append(out, fmt.Sprintf("%d unused outside", unused))
	}

	if complex > 0 {
		out = append(out, fmt.Sprintf("%d complex", complex))
	}

	return out
}

// effects names what a function does beyond computing: the outside world
// it reaches through the standard library (fs, env, net, db, exec, time,
// rand, log, stdio, os) and the concurrency it uses (go, chan, sync).
func effects(fd *ast.FuncDecl, info *types.Info) []string {
	found := map[string]bool{}
	ast.Inspect(fd.Body, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.GoStmt:
			found["go"] = true
		case *ast.SendStmt:
			found["chan"] = true
		case *ast.UnaryExpr:
			if n.Op == token.ARROW {
				found["chan"] = true
			}
		case *ast.SelectStmt:
			found["chan"] = true
		case *ast.Ident:
			if e := effectOf(info.Uses[n]); e != "" {
				found[e] = true
			}
		}

		return true
	})
	var out []string
	for _, e := range []string{"fs", "env", "net", "db", "exec", "os", "time", "rand", "log", "stdio", "go", "chan", "sync"} {
		if found[e] {
			out = append(out, e)
		}
	}

	return out
}

var osEnv = map[string]bool{"Getenv": true, "LookupEnv": true, "Setenv": true, "Unsetenv": true, "Environ": true, "ExpandEnv": true, "Clearenv": true}
var timeNow = map[string]bool{"Now": true, "Since": true, "Until": true, "Sleep": true, "After": true, "AfterFunc": true, "Tick": true, "NewTimer": true, "NewTicker": true}
var fsWalk = map[string]bool{"Walk": true, "WalkDir": true, "Glob": true, "EvalSymlinks": true, "Abs": true}
var fmtPrint = map[string]bool{"Print": true, "Printf": true, "Println": true, "Scan": true, "Scanf": true, "Scanln": true}

func effectOf(obj types.Object) string {
	if obj == nil || obj.Pkg() == nil {
		return ""
	}

	path, name := obj.Pkg().Path(), obj.Name()
	switch path {
	case "net", "net/http", "net/rpc", "net/smtp", "net/textproto", "crypto/tls":
		return "net"
	case "database/sql":
		return "db"
	case "os/exec":
		return "exec"
	case "os/signal", "syscall":
		return "os"
	case "io/ioutil", "io/fs":
		return "fs"
	case "math/rand", "math/rand/v2", "crypto/rand":
		return "rand"
	case "log", "log/slog":
		return "log"
	case "sync":
		return "sync"
	case "time":
		if timeNow[name] {
			return "time"
		}
	case "path/filepath":
		if fsWalk[name] {
			return "fs"
		}
	case "fmt":
		if fmtPrint[name] {
			return "stdio"
		}
	case "os":
		switch {
		case osEnv[name]:
			return "env"
		case name == "Stdin" || name == "Stdout" || name == "Stderr":
			return "stdio"
		case name == "Exit" || name == "Getpid" || name == "Args" || name == "Hostname":
			return "os"
		}

		return "fs"
	}

	return ""
}

// cognitive is a function's cognitive complexity as gocognit counts it:
// +1 for each break in the linear flow (if, else, switch, select, for,
// labelled jumps, a sequence of && or ||, recursion), plus how deeply
// nested it is, so nesting costs more than length.
func cognitive(fd *ast.FuncDecl, info *types.Info, self *types.Func) int {
	c := &cogn{info: info, self: self}
	if fd.Body != nil {
		c.children(fd.Body, 0)
	}

	return c.score
}

type cogn struct {
	info  *types.Info
	self  *types.Func
	score int
}

func (c *cogn) children(root ast.Node, nest int) {
	ast.Inspect(root, func(n ast.Node) bool {
		if n == root {
			return true
		}

		return c.node(n, nest)
	})
}

func (c *cogn) opt(n ast.Node, nest int) {
	if n == nil {
		return
	}

	if c.node(n, nest) {
		c.children(n, nest)
	}
}

// node scores n; false when it has walked n's children itself.
func (c *cogn) node(n ast.Node, nest int) bool {
	switch n := n.(type) {
	case *ast.IfStmt:
		c.ifStmt(n, nest, false)
		return false
	case *ast.ForStmt:
		c.score += 1 + nest
		if n.Init != nil {
			c.opt(n.Init, nest)
		}

		if n.Cond != nil {
			c.opt(n.Cond, nest)
		}

		if n.Post != nil {
			c.opt(n.Post, nest)
		}

		c.children(n.Body, nest+1)
		return false
	case *ast.RangeStmt:
		c.score += 1 + nest
		c.opt(n.X, nest)
		c.children(n.Body, nest+1)
		return false
	case *ast.SwitchStmt:
		c.score += 1 + nest
		if n.Init != nil {
			c.opt(n.Init, nest)
		}

		if n.Tag != nil {
			c.opt(n.Tag, nest)
		}

		c.children(n.Body, nest+1)
		return false
	case *ast.TypeSwitchStmt:
		c.score += 1 + nest
		if n.Init != nil {
			c.opt(n.Init, nest)
		}

		c.opt(n.Assign, nest)
		c.children(n.Body, nest+1)
		return false
	case *ast.SelectStmt:
		c.score += 1 + nest
		c.children(n.Body, nest+1)
		return false
	case *ast.FuncLit:
		c.children(n.Body, nest+1)
		return false
	case *ast.BranchStmt:
		if n.Label != nil || n.Tok == token.GOTO {
			c.score++
		}
	case *ast.BinaryExpr:
		if n.Op == token.LAND || n.Op == token.LOR {
			var ops []token.Token
			var operands []ast.Expr
			var flatten func(e ast.Expr)
			flatten = func(e ast.Expr) {
				if b, ok := ast.Unparen(e).(*ast.BinaryExpr); ok && (b.Op == token.LAND || b.Op == token.LOR) {
					flatten(b.X)
					ops = append(ops, b.Op)
					flatten(b.Y)
					return
				}

				operands = append(operands, e)
			}
			flatten(n)
			for i, op := range ops {
				if i == 0 || op != ops[i-1] {
					c.score++
				}
			}

			for _, e := range operands {
				c.opt(e, nest)
			}

			return false
		}
	case *ast.CallExpr:
		if c.info != nil && c.self != nil {
			if callee := typeutil.StaticCallee(c.info, n); callee != nil && callee.Origin() == c.self {
				c.score++
			}
		}
	}

	return true
}

func (c *cogn) ifStmt(s *ast.IfStmt, nest int, elseIf bool) {
	if elseIf {
		c.score++
	} else {
		c.score += 1 + nest
	}

	if s.Init != nil {
		c.opt(s.Init, nest)
	}

	c.opt(s.Cond, nest)
	c.children(s.Body, nest+1)
	switch e := s.Else.(type) {
	case *ast.IfStmt:
		c.ifStmt(e, nest, true)
	case *ast.BlockStmt:
		c.score++
		c.children(e, nest+1)
	}
}
