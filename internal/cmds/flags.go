package cmds

import (
	"fmt"
	"go/ast"
	"go/constant"
	"go/types"
	"strings"
	"time"

	"golang.org/x/tools/go/packages"
	"golang.org/x/tools/go/types/typeutil"

	"github.com/shrukan/wayfinder/internal/tree"
)

// Flags, from the libraries' public APIs:
//
//   - urfave/cli: literals of its flag types in a command's Flags field
//     (v1 and v2 StringFlag, BoolFlag, …; v3 FlagBase[T, …], which its
//     StringFlag, BoolFlag, … alias), followed like commands are.
//   - cobra: method calls on the *pflag.FlagSet that cmd.Flags(),
//     cmd.PersistentFlags() or cmd.LocalFlags() return. pflag's ~100
//     defining methods share their parameter names (name, shorthand, value,
//     usage), which is what the arguments are read by.

const pflagPkg = "github.com/spf13/pflag"

// classifyFlag reports whether t (through pointers) is a urfave/cli flag type.
func classifyFlag(t types.Type) *framework {
	named := namedOf(t)
	if named == nil || named.Obj().Pkg() == nil {
		return nil
	}

	fw := frameworkFor(named.Obj().Pkg().Path())
	if fw == nil || fw.adder != "" { // cobra's flags are pflag calls
		return nil
	}

	name := named.Obj().Name()
	if _, isStruct := named.Underlying().(*types.Struct); !isStruct {
		return nil
	}

	if name == "FlagBase" || strings.HasSuffix(name, "Flag") {
		return fw
	}

	return nil
}

func namedOf(t types.Type) *types.Named {
	if t == nil {
		return nil
	}

	for {
		ptr, ok := types.Unalias(t).(*types.Pointer)
		if !ok {
			break
		}

		t = ptr.Elem()
	}

	named, _ := types.Unalias(t).(*types.Named)
	return named
}

// flagish reports whether values of t can carry urfave/cli flags: a flag, the
// Flag interface, or a slice or array of them.
func flagish(t types.Type) bool {
	if t == nil {
		return false
	}

	if classifyFlag(t) != nil {
		return true
	}

	if named := namedOf(t); named != nil && named.Obj().Pkg() != nil && named.Obj().Name() == "Flag" {
		if frameworkFor(named.Obj().Pkg().Path()) != nil {
			return true
		}
	}

	switch u := t.Underlying().(type) {
	case *types.Slice:
		return flagish(u.Elem())
	case *types.Array:
		return flagish(u.Elem())
	}

	return false
}

// isFlagSet reports whether t is pflag's *FlagSet, which cobra's flags are
// defined on.
func isFlagSet(t types.Type) bool {
	named := namedOf(t)
	return named != nil && named.Obj().Pkg() != nil && named.Obj().Pkg().Path() == pflagPkg && named.Obj().Name() == "FlagSet"
}

// carries reports whether values of t are followed: they can be or hold
// commands or flags.
func carries(t types.Type) bool { return commandish(t) || flagish(t) || isFlagSet(t) }

// flagUse is one flag of a command, and the item of its Flags list it came
// through. A literal inside a helper that builds flags (envcli.Flag(…),
// newFlag("x")) is one site reached by many calls: each call is its own flag,
// and where the name is computed the call says which one it is.
type flagUse struct {
	s   *site
	via ref
	// other literals the same call may build: a helper that picks the flag
	// type in branches is still one flag per call
	alts []*site
}

// pflagDef is a cobra flag definition and the FlagSet it is defined on.
type pflagDef struct {
	s    *site
	recv ref
}

// mark is a cobra MarkFlagRequired call.
type mark struct {
	recv ref
	name ref
}

// indexPflag records a pflag defining call such as
// fs.StringVarP(&addr, "addr", "a", ":8080", "address") as a flag site.
func (a *analyzer) indexPflag(p *packages.Package, call *ast.CallExpr, callee *types.Func, sig *types.Signature) {
	sel, ok := ast.Unparen(call.Fun).(*ast.SelectorExpr)
	if !ok {
		return
	}

	params := sig.Params()
	at := map[string]int{}
	for i := 0; i < params.Len(); i++ {
		at[params.At(i).Name()] = i
	}

	// a definition has a name and a usage; Lookup, Set, MarkHidden, … do not
	ni, hasName := at["name"]
	ui, hasUsage := at["usage"]
	if !hasName || !hasUsage || ni >= len(call.Args) || ui >= len(call.Args) {
		return
	}

	s := a.newSite(frameworkFor("github.com/spf13/cobra"), call.Pos(), p, call)
	s.kind = "flag"
	s.set["Name"] = []ref{{e: call.Args[ni], p: p}}
	s.set["Usage"] = []ref{{e: call.Args[ui], p: p}}
	if si, ok := at["shorthand"]; ok && si < len(call.Args) {
		s.set["Shorthand"] = []ref{{e: call.Args[si], p: p}}
	}

	// the type: of the default value, else of the variable it fills, else of
	// the pflag.Value given to Var
	if vi, ok := at["value"]; ok && vi < len(call.Args) {
		s.set["Value"] = []ref{{e: call.Args[vi], p: p}}
		s.flagType = shortType(params.At(vi).Type())
		if _, isIface := params.At(vi).Type().Underlying().(*types.Interface); isIface {
			s.flagType = shortType(p.TypesInfo.TypeOf(call.Args[vi]))
			delete(s.set, "Value")
		}
	} else if pi, ok := at["p"]; ok {
		if ptr, ok := params.At(pi).Type().(*types.Pointer); ok {
			s.flagType = shortType(ptr.Elem())
		}
	}

	a.pflags = append(a.pflags, pflagDef{s: s, recv: ref{e: sel.X, p: p}})
}

func shortType(t types.Type) string {
	if t == nil {
		return ""
	}

	return types.TypeString(t, func(p *types.Package) string { return p.Name() })
}

// flagSetOwners returns the commands a *pflag.FlagSet expression belongs to,
// and whether it is their persistent set (inherited by subcommands).
func (a *analyzer) flagSetOwners(r ref, depth int) (owners []*site, persistent bool) {
	if depth > 8 {
		return nil, false
	}

	info := r.p.TypesInfo
	switch e := ast.Unparen(r.e).(type) {
	case *ast.CallExpr:
		fn := typeutil.StaticCallee(info, e)
		sel, ok := ast.Unparen(e.Fun).(*ast.SelectorExpr)
		if fn == nil || !ok {
			return nil, false
		}

		sig := fn.Type().(*types.Signature)
		if sig.Recv() == nil || classify(sig.Recv().Type()) == nil {
			// a function returning a FlagSet: follow what it returns
			var out []*site
			for _, ret := range a.returns[fn.Origin()] {
				o, pers := a.flagSetOwners(ret, depth+1)
				out, persistent = append(out, o...), persistent || pers
			}

			return out, persistent
		}

		switch fn.Name() {
		case "Flags", "LocalFlags":
			return a.resolve(ref{e: sel.X, p: r.p}), false
		case "PersistentFlags":
			return a.resolve(ref{e: sel.X, p: r.p}), true
		}
	case *ast.Ident:
		if v, ok := info.Uses[e].(*types.Var); ok {
			for _, val := range a.values[v] {
				o, pers := a.flagSetOwners(val, depth+1)
				owners, persistent = append(owners, o...), persistent || pers
			}
		}
	}

	return owners, persistent
}

// attachFlags links flags to their commands: urfave's through the Flags
// field, cobra's through the FlagSet they are defined on.
func (a *analyzer) attachFlags() {
	for _, def := range a.pflags {
		owners, persistent := a.flagSetOwners(def.recv, 0)
		def.s.persistent = persistent
		for _, o := range owners {
			o.flags = a.addFlag(o.flags, flagUse{s: def.s})
		}
	}

	for _, s := range a.sites {
		if s.kind != "command" {
			continue
		}

		for _, r := range s.set["Flags"] {
			for _, item := range a.flatten(r) {
				found := a.resolve(item)
				if len(found) == 0 && !isFieldRead(item) && !isNil(item) {
					s.flagUnresolved = append(s.flagUnresolved, item)
				}

				for _, f := range found {
					if f.kind == "flag" {
						s.flags = a.addFlag(s.flags, flagUse{s: f, via: item})
					}
				}
			}
		}
	}

	for _, m := range a.marks {
		names, ok := a.strValues(m.name, 0)
		if !ok {
			continue
		}

		for _, s := range a.resolve(m.recv) {
			for _, use := range s.flags {
				f := use.s
				for _, n := range a.flagNames(f) {
					for _, want := range names {
						if strings.TrimLeft(n, "-") == want {
							f.required = true
						}
					}
				}
			}
		}
	}
}

// addFlag adds a flag once: by its site where its name is fixed, by site
// and call where the name is computed per call.
func (a *analyzer) addFlag(list []flagUse, u flagUse) []flagUse {
	// only a call that returns one flag is one flag; a call returning a list
	// holds as many as the list does
	perCall := !a.fixedName(u.s) && u.via.e != nil && !isListExpr(u.via)
	for i, x := range list {
		if x.s == u.s && (!perCall || x.via.e == u.via.e) {
			return list
		}

		if perCall && x.via.e == u.via.e && !a.fixedName(x.s) {
			for _, alt := range x.alts {
				if alt == u.s {
					return list
				}
			}

			list[i].alts = append(list[i].alts, u.s)
			return list
		}
	}

	return append(list, u)
}

func isListExpr(r ref) bool {
	_, ok := r.p.TypesInfo.TypeOf(r.e).Underlying().(*types.Slice)
	return ok
}

func (a *analyzer) fixedName(f *site) bool {
	r, ok := last(f.set["Name"])
	if !ok {
		return false
	}

	_, fixed := a.strValues(r, 0)
	return fixed
}

// flagNames are a flag's names as typed: --long and -s.
func (a *analyzer) flagNames(f *site) []string {
	var names []string
	add := func(n string) {
		n = strings.TrimSpace(n)
		if n == "" {
			return
		}

		if len(n) == 1 {
			names = append(names, "-"+n)
		} else {
			names = append(names, "--"+n)
		}
	}
	if r, ok := last(f.set["Name"]); ok {
		if vals, ok := a.strValues(r, 0); ok {
			for _, v := range vals {
				// v1 spells aliases in the name: "lang, l"
				for _, part := range strings.Split(v, ",") {
					add(part)
				}
			}
		} else {
			names = append(names, types.ExprString(r.e))
		}
	}

	for _, alias := range a.strs(f, "Aliases") {
		add(alias)
	}

	if r, ok := last(f.set["Shorthand"]); ok {
		if vals, ok := a.strValues(r, 0); ok && len(vals) == 1 {
			add(vals[0])
		}
	}

	return names
}

// flagNode describes one flag: names, then what it is and where its value
// may come from as badges, and its usage.
func (a *analyzer) flagNode(use flagUse) *tree.Node {
	f := use.s
	n := &tree.Node{
		Label: strings.Join(a.flagNames(f), ", "),
		Kind:  "flag",
		Loc:   tree.At(f.p.Fset, f.pos),
	}
	if !a.fixedName(f) && use.via.e != nil {
		// the name is computed: the call that made this flag says which it
		// is, and its arguments are what the helper's parameters hold
		if call, ok := ast.Unparen(use.via.e).(*ast.CallExpr); ok {
			n.Label = "‹" + shorten(types.ExprString(call), 72) + "›"
			n.Loc = tree.At(use.via.p.Fset, call.Pos())
			a.bindCall(use.via.p, call)
			defer func() { a.bind = nil }()
			if names := a.flagNames(f); len(names) > 0 && strings.HasPrefix(names[0], "-") {
				n.Label = strings.Join(names, ", ")
			}
		}
	}

	if usage, ok := a.str(f, "Usage"); ok {
		n.Detail = usage
	}

	valueTypes := []string{a.flagTypeOf(f)}
	for _, alt := range use.alts {
		if t := a.flagTypeOf(alt); t != "" && !contains(valueTypes, t) {
			valueTypes = append(valueTypes, t)
		}
	}

	if t := strings.Join(valueTypes, "|"); t != "" {
		n.Badges = append(n.Badges, t)
	}

	if def := a.flagDefault(f); def != "" {
		n.Badges = append(n.Badges, "="+def)
	}

	n.Badges = append(n.Badges, a.flagSources(f)...)
	if f.required || a.boolField(f, "Required") {
		n.Badges = append(n.Badges, "required")
	}

	if a.boolField(f, "Hidden") {
		n.Badges = append(n.Badges, "hidden")
	}

	if dep, ok := a.str(f, "Deprecated"); ok && dep != "" {
		n.Badges = append(n.Badges, "deprecated")
	}

	if f.persistent {
		n.Badges = append(n.Badges, "persistent")
	}

	return n
}

// bindCall fixes the parameters of call's callee to its arguments.
func (a *analyzer) bindCall(p *packages.Package, call *ast.CallExpr) {
	fn := typeutil.StaticCallee(p.TypesInfo, call)
	if fn == nil {
		return
	}

	sig := fn.Origin().Type().(*types.Signature)
	a.bind = map[*types.Var]ref{}
	for i, arg := range call.Args {
		if i >= sig.Params().Len() || (sig.Variadic() && i >= sig.Params().Len()-1) {
			break
		}

		a.bind[sig.Params().At(i)] = ref{e: arg, p: p}
	}
}

// flagTypeOf is the type of a flag's value: of its Value field for urfave
// (v3's FlagBase[T] instantiated), from the call for cobra.
func (a *analyzer) flagTypeOf(f *site) string {
	if f.flagType != "" {
		return f.flagType
	}

	named := namedOf(f.p.TypesInfo.TypeOf(f.at))
	if named == nil {
		return ""
	}

	if st, ok := named.Underlying().(*types.Struct); ok {
		for i := 0; i < st.NumFields(); i++ {
			if st.Field(i).Name() == "Value" {
				return shortType(st.Field(i).Type())
			}
		}
	}

	// v1's BoolFlag has no Value field: the type is in the name
	return strings.ToLower(strings.TrimSuffix(named.Obj().Name(), "Flag"))
}

// flagDefault is the default as help shows it: DefaultText, else Value.
func (a *analyzer) flagDefault(f *site) string {
	if text, ok := a.str(f, "DefaultText"); ok && text != "" {
		return text
	}

	r, ok := last(f.set["Value"])
	if !ok {
		return ""
	}

	if tv := r.p.TypesInfo.Types[r.e]; tv.Value != nil {
		if named := namedOf(tv.Type); named != nil && named.Obj().Pkg() != nil &&
			named.Obj().Pkg().Path() == "time" && named.Obj().Name() == "Duration" {
			if ns, ok := constant.Int64Val(tv.Value); ok {
				return time.Duration(ns).String()
			}
		}

		if tv.Value.Kind() == constant.Bool && !constant.BoolVal(tv.Value) {
			return "" // false says nothing
		}

		if tv.Value.Kind() == constant.String && constant.StringVal(tv.Value) == "" {
			return ""
		}

		return tv.Value.ExactString()
	}

	return shorten(types.ExprString(r.e), 32)
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}

	return false
}

func shorten(s string, max int) string {
	if r := []rune(s); len(r) > max {
		return string(r[:max-1]) + "…"
	}

	return s
}

// flagSources are where else a flag's value may come from: environment
// variables ($NAME) and files (file:path), in all three urfave spellings.
func (a *analyzer) flagSources(f *site) []string {
	var out []string
	for _, field := range []string{"EnvVar", "EnvVars"} {
		for _, r := range f.set[field] {
			for _, v := range a.stringsOf(r) {
				for _, part := range strings.Split(v, ",") {
					if part = strings.TrimSpace(part); part != "" {
						out = append(out, "$"+part)
					}
				}
			}
		}
	}

	for _, r := range f.set["FilePath"] {
		for _, v := range a.stringsOf(r) {
			out = append(out, "file:"+v)
		}
	}

	// v3: Sources: cli.EnvVars(…), cli.Files(…), cli.NewValueSourceChain(cli.EnvVar(…), …)
	for _, r := range f.set["Sources"] {
		ast.Inspect(r.e, func(n ast.Node) bool {
			call, ok := n.(*ast.CallExpr)
			if !ok {
				return true
			}

			fn := typeutil.StaticCallee(r.p.TypesInfo, call)
			if fn == nil || fn.Pkg() == nil || frameworkFor(fn.Pkg().Path()) == nil {
				return true
			}

			prefix := ""
			switch fn.Name() {
			case "EnvVars", "EnvVar":
				prefix = "$"
			case "Files", "File":
				prefix = "file:"
			default:
				return true
			}

			for _, arg := range call.Args {
				for _, v := range a.stringsOf(ref{e: arg, p: r.p}) {
					out = append(out, prefix+v)
				}
			}

			return false
		})
	}

	return out
}

// stringsOf evaluates a string or a literal list of strings.
func (a *analyzer) stringsOf(r ref) []string {
	if lit, ok := ast.Unparen(r.e).(*ast.CompositeLit); ok {
		var out []string
		for _, el := range lit.Elts {
			out = append(out, a.stringsOf(ref{e: el, p: r.p})...)
		}

		return out
	}

	vals, ok := a.strValues(r, 0)
	if !ok {
		return []string{"‹" + types.ExprString(r.e) + "›"}
	}

	return vals
}

func (a *analyzer) boolField(s *site, field string) bool {
	r, ok := last(s.set[field])
	if !ok {
		return false
	}

	tv := r.p.TypesInfo.Types[r.e]
	return tv.Value != nil && tv.Value.Kind() == constant.Bool && constant.BoolVal(tv.Value)
}

// flagsNode groups a command's flags under one entry, collapsed by default
// in the viewer like any other.
func (a *analyzer) flagsNode(s *site) *tree.Node {
	count := len(s.flags) + len(s.flagUnresolved)
	if count == 0 {
		return nil
	}

	g := &tree.Node{Label: fmt.Sprintf("flags (%d)", count), Kind: "flags"}
	for _, use := range s.flags {
		g.Children = append(g.Children, a.flagNode(use))
	}

	for _, r := range s.flagUnresolved {
		g.Children = append(g.Children, &tree.Node{
			Label:  types.ExprString(r.e),
			Kind:   "unresolved",
			Detail: "flags wayfinder could not follow",
			Loc:    tree.At(r.p.Fset, r.e.Pos()),
		})
	}

	return g
}

// commandDoc is what help prints beyond the usage line: the arguments and
// the long description.
func (a *analyzer) commandDoc(s *site) string {
	var parts []string
	if s.fw.nameIsUse {
		if use, ok := a.str(s, "Use"); ok && strings.Contains(use, " ") {
			parts = append(parts, "usage: "+use)
		}

		if long, ok := a.str(s, "Long"); ok && long != "" {
			parts = append(parts, long)
		}

		return strings.Join(parts, "\n\n")
	}

	if args, ok := a.str(s, "ArgsUsage"); ok && args != "" {
		parts = append(parts, "arguments: "+args)
	}

	if desc, ok := a.str(s, "Description"); ok && desc != "" {
		parts = append(parts, desc)
	}

	return strings.Join(parts, "\n\n")
}
