package impact

import (
	"go/ast"
	"go/token"
	"go/types"
	"maps"
	"regexp"
	"strings"

	"golang.org/x/tools/go/packages"
)

// Besides being called, a function is passed on (a handler, a callback),
// and types, variables and constants are used: whatever mentions one may
// change with it. A mention is recorded by where the thing mentioned is, and
// turned into the declaration there once every package is read; a struct's
// field or an interface's method is part of its type.
type uses struct {
	// file:line of what is mentioned → the declarations (by key) that do
	at map[string]map[string]bool
	// file:line → the type, variable or constant (by key) declared there,
	// for every line of its declaration
	owner map[string]string
	// a method's name → the declarations whose templates call it
	templates map[string]map[string]bool
}

// text/template calls methods by name: {{range .VisibleFlags}}.
var (
	action = regexp.MustCompile(`(?s)\{\{.*?\}\}`)
	member = regexp.MustCompile(`\.(\p{Lu}\w*)`)
)

// template records the methods that lit, where it is a template, may call.
// The type it is given is not known here, so any method of that name counts.
func (u *uses) template(lit *ast.BasicLit, key string) {
	if lit.Kind != token.STRING || !strings.Contains(lit.Value, "{{") {
		return
	}

	for _, a := range action.FindAllString(lit.Value, -1) {
		for _, m := range member.FindAllStringSubmatch(a, -1) {
			if u.templates[m[1]] == nil {
				u.templates[m[1]] = map[string]bool{}
			}

			u.templates[m[1]][key] = true
		}
	}
}

// mention records what node, part of the declaration key, mentions.
func (u *uses) mention(p *packages.Package, module string, node ast.Node, key string) {
	ast.Inspect(node, func(n ast.Node) bool {
		if lit, ok := n.(*ast.BasicLit); ok {
			u.template(lit, key)
		}

		id, ok := n.(*ast.Ident)
		if !ok {
			return true
		}

		obj := p.TypesInfo.Uses[id]
		if obj == nil || obj.Pkg() == nil || !inside(obj.Pkg().Path(), module) {
			return true
		}

		// a generic type's own, not an instance's
		switch o := obj.(type) {
		case *types.Func:
			obj = o.Origin()
		case *types.Var:
			obj = o.Origin()
		case *types.PkgName:
			return true
		}

		at := keyOf(p.Fset, obj.Pos())
		if u.at[at] == nil {
			u.at[at] = map[string]bool{}
		}

		u.at[at][key] = true
		return true
	})
}

// connect adds the mentions to g, but where a call says more already.
func (u *uses) connect(g *graph) {
	for at, users := range u.at {
		key := at
		if g.fns[key] == nil {
			key = u.owner[at]
		}

		if key == "" {
			continue // a parameter or a variable of a function
		}

		for user := range users {
			g.may(key, user)
		}
	}

	for key, f := range g.fns {
		if !f.method {
			continue
		}

		for user := range u.templates[f.name[strings.LastIndexByte(f.name, '.')+1:]] {
			g.may(key, user)
		}
	}
}

// startup connects what Go runs without being called: an init function acts
// on the package variables it mentions (commands added to their parent), or
// where it mentions none, on all of its package, as TestMain does.
func startup(g *graph) {
	tests := map[string][]string{}
	for key, f := range g.fns {
		if f.test {
			tests[f.pkg] = append(tests[f.pkg], key)
		}
	}

	variables := map[string][]string{} // init's key → the variables it mentions
	for key, f := range g.fns {
		if f.decl != "var" {
			continue
		}

		for user := range g.callers[key] {
			if g.fns[user] != nil && g.fns[user].name == "init" {
				variables[user] = append(variables[user], key)
			}
		}
	}

	for key, f := range g.fns {
		if f.decl != "" || (f.name != "init" && f.name != "TestMain") {
			continue
		}

		on := variables[key]
		if len(on) == 0 || f.name == "TestMain" {
			on = tests[f.pkg]
		}

		for _, k := range on {
			g.may(key, k)
		}
	}
}

// outside are the interfaces of the packages the module imports: their code
// calls the methods of the module's types (ServeHTTP, String, MarshalJSON)
// wherever it is given one, which no call in the module shows.
type outside struct {
	seen   map[string]bool
	ifaces []map[string]string // each: method Id → signature
}

func (o *outside) read(p *packages.Package, module string) {
	for _, imp := range p.Types.Imports() {
		if o.seen[imp.Path()] || inside(imp.Path(), module) {
			continue
		}

		o.seen[imp.Path()] = true
		for _, name := range imp.Scope().Names() {
			tn, ok := imp.Scope().Lookup(name).(*types.TypeName)
			if !ok || !tn.Exported() {
				continue
			}

			if iface, ok := tn.Type().Underlying().(*types.Interface); ok && iface.IsMethodSet() && !iface.Empty() {
				o.ifaces = append(o.ifaces, methodsOf(iface))
			}
		}
	}
}

// builtin are the interfaces no package's scope names: the predeclared
// error, and what the errors package asks of one.
var builtin = []map[string]string{
	{"Error": "0;1;string;false"},
	{"Is": "1;error;1;bool;false"},
	{"As": "1;any;1;bool;false"},
	{"Unwrap": "0;1;error;false"},
	{"Unwrap": "0;1;[]error;false"},
}

// connect makes the methods called from outside the module depend on what
// mentions their type, which is where a value of it may be handed out.
func (o *outside) connect(g *graph, concretes []*concrete, owner map[string]string) {
	all := append(append([]map[string]string{}, builtin...), o.ifaces...)
	for _, c := range concretes {
		users := maps.Clone(g.callers[owner[c.at]])
		if len(users) == 0 {
			continue
		}

		for _, methods := range all {
			if !c.implements(methods) {
				continue
			}

			for id := range methods {
				if g.fns[c.keys[id]] == nil {
					continue
				}

				for user := range users {
					g.may(c.keys[id], user)
				}
			}
		}
	}
}

// isTest tells whether go test takes a function of a test file as a test:
// what follows the prefix does not start in lower case, and TestMain is not
// one.
func isTest(name string) bool {
	for _, prefix := range []string{"Test", "Benchmark", "Fuzz", "Example"} {
		if rest, ok := strings.CutPrefix(name, prefix); ok && name != "TestMain" {
			return rest == "" || rest[0] < 'a' || rest[0] > 'z'
		}
	}

	return false
}
