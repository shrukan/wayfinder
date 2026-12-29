package impact

import (
	"fmt"
	"go/ast"
	"go/types"
	"sort"
	"strings"

	"golang.org/x/tools/go/packages"
	"golang.org/x/tools/go/types/typeutil"
)

// A call through an interface may reach the method of every type of the
// module that implements it. Types are compared by how they are written
// (package path and name) and not by identity: a package and its test
// variant are type-checked apart, and each has its own objects for the same
// type.

// ifaceCall is an interface's method that is called, and the functions
// (by key) that call it.
type ifaceCall struct {
	method  string            // the method called, by its Id
	methods map[string]string // all of the interface's: Id → signature
	callers map[string]bool
}

// concrete is a type's methods: Id → signature, and where each is declared.
type concrete struct {
	at   string // file:line of the type
	sigs map[string]string
	keys map[string]string
}

type ifaces struct {
	calls map[string]*ifaceCall
	types []*concrete
}

// call records call where it goes through an interface.
func (i *ifaces) call(p *packages.Package, call *ast.CallExpr, caller string) {
	callee, ok := typeutil.Callee(p.TypesInfo, call).(*types.Func)
	if !ok || callee.Signature().Recv() == nil {
		return
	}

	declared, ok := callee.Signature().Recv().Type().Underlying().(*types.Interface)
	if !ok || callee.Pkg() == nil {
		// not an interface's, or the predeclared error's: nearly every
		// function calls Error, which would connect everything (see outside)
		return
	}

	// the interface the value has, which may ask for more than the embedded
	// one that declares the method
	iface := declared
	if sel, ok := ast.Unparen(call.Fun).(*ast.SelectorExpr); ok {
		if s := p.TypesInfo.Selections[sel]; s != nil {
			if own, ok := s.Recv().Underlying().(*types.Interface); ok {
				iface = own
			}
		}
	}

	methods := methodsOf(iface)
	parts := make([]string, 0, len(methods))
	for id, sig := range methods {
		parts = append(parts, id+sig)
	}

	sort.Strings(parts)
	key := callee.Id() + "|" + strings.Join(parts, "|")
	if i.calls[key] == nil {
		i.calls[key] = &ifaceCall{method: callee.Id(), methods: methods, callers: map[string]bool{}}
	}

	i.calls[key].callers[caller] = true
}

// declare records the types p declares, with every method they have,
// embedded ones included.
func (i *ifaces) declare(p *packages.Package) {
	for _, obj := range p.TypesInfo.Defs {
		tn, ok := obj.(*types.TypeName)
		if !ok || tn.IsAlias() {
			continue
		}

		named, ok := tn.Type().(*types.Named)
		if !ok || types.IsInterface(named) {
			continue
		}

		set := types.NewMethodSet(types.NewPointer(named))
		if set.Len() == 0 {
			continue
		}

		c := &concrete{at: keyOf(p.Fset, tn.Pos()), sigs: map[string]string{}, keys: map[string]string{}}
		for s := range set.Methods() {
			m, ok := s.Obj().(*types.Func)
			if !ok {
				continue
			}

			c.sigs[m.Id()] = signature(m)
			c.keys[m.Id()] = keyOf(p.Fset, m.Origin().Pos())
		}

		i.types = append(i.types, c)
	}
}

// connect adds to g the calls through interfaces, to every method they may
// reach. Static calls stay what they are.
func (i *ifaces) connect(g *graph) {
	for _, call := range i.calls {
		for _, c := range i.types {
			if !c.implements(call.methods) {
				continue
			}

			callee := c.keys[call.method]
			if g.fns[callee] == nil {
				continue // promoted from another module's type
			}

			for caller := range call.callers {
				g.may(callee, caller)
			}
		}
	}
}

func methodsOf(iface *types.Interface) map[string]string {
	out := map[string]string{}
	for m := range iface.Methods() {
		out[m.Id()] = signature(m)
	}

	return out
}

func (c *concrete) implements(methods map[string]string) bool {
	for id, want := range methods {
		got, ok := c.sigs[id]
		if !ok || !sameSignature(want, got) {
			return false
		}
	}

	return true
}

// open stands for a type that cannot be compared as text: a type parameter,
// or a function, whose parameters may be named. It is the same as any.
const open = "?"

// signature is a method's parameter and result types, without their names.
func signature(m *types.Func) string {
	sig := m.Signature()
	var parts []string
	for _, tuple := range []*types.Tuple{sig.Params(), sig.Results()} {
		parts = append(parts, fmt.Sprint(tuple.Len()))
		for v := range tuple.Variables() {
			t := typeName(v.Type())
			if strings.Contains(t, open) {
				t = open
			}

			parts = append(parts, t)
		}
	}

	return strings.Join(append(parts, fmt.Sprint(sig.Variadic())), ";")
}

func sameSignature(a, b string) bool {
	if a == b {
		return true
	}

	as, bs := strings.Split(a, ";"), strings.Split(b, ";")
	if len(as) != len(bs) {
		return false
	}

	for i := range as {
		if as[i] != bs[i] && as[i] != open && bs[i] != open {
			return false
		}
	}

	return true
}

func typeName(t types.Type) string {
	switch t := types.Unalias(t).(type) {
	case *types.Basic:
		return types.Typ[t.Kind()].Name() // byte is uint8
	case *types.Pointer:
		return "*" + typeName(t.Elem())
	case *types.Slice:
		return "[]" + typeName(t.Elem())
	case *types.Array:
		return fmt.Sprintf("[%d]%s", t.Len(), typeName(t.Elem()))
	case *types.Map:
		return "map[" + typeName(t.Key()) + "]" + typeName(t.Elem())
	case *types.Chan:
		return fmt.Sprintf("chan%d %s", t.Dir(), typeName(t.Elem()))
	case *types.Named:
		name := t.Obj().Name()
		if t.Obj().Pkg() != nil {
			name = t.Obj().Pkg().Path() + "." + name
		}

		for a := range t.TypeArgs().Types() {
			name += "[" + typeName(a) + "]"
		}

		return name
	case *types.Interface:
		if t.Empty() {
			return "any"
		}
	}

	return open
}
