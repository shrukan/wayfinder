package impact

import (
	"go/ast"
	"go/token"
	"strings"
)

// minor is why it matters less that no test reaches f, or "": a test goes
// through what a package exports, and a getter or setter has nothing to get
// wrong.
func (f *fn) minor() string {
	switch {
	case !exported(f.name):
		return "unexported"
	case f.accessor:
		return "getter or setter"
	}

	return ""
}

// exported tells whether a function, or a method and its type, can be used
// from other packages.
func exported(name string) bool {
	for _, part := range strings.Split(name, ".") {
		if !ast.IsExported(part) {
			return false
		}
	}

	return true
}

// isAccessor tells whether a method only returns a field, or only sets one
// to its parameter (and may return its receiver, to chain).
func isAccessor(fd *ast.FuncDecl) bool {
	if fd.Recv == nil || fd.Body == nil || len(fd.Recv.List) != 1 || len(fd.Recv.List[0].Names) != 1 {
		return false
	}

	recv := fd.Recv.List[0].Names[0].Name
	body := fd.Body.List
	switch fd.Type.Params.NumFields() {
	case 0:
		if len(body) != 1 {
			return false
		}

		ret, ok := body[0].(*ast.ReturnStmt)
		return ok && len(ret.Results) == 1 && isField(ret.Results[0], recv)
	case 1:
		if len(body) == 2 {
			ret, ok := body[1].(*ast.ReturnStmt)
			if !ok || len(ret.Results) > 1 || len(ret.Results) == 1 && !isName(ret.Results[0], recv) {
				return false
			}
		} else if len(body) != 1 {
			return false
		}

		set, ok := body[0].(*ast.AssignStmt)
		names := fd.Type.Params.List[0].Names
		return ok && set.Tok == token.ASSIGN && len(set.Lhs) == 1 && len(set.Rhs) == 1 && len(names) == 1 &&
			isField(set.Lhs[0], recv) && isName(set.Rhs[0], names[0].Name)
	}

	return false
}

func isName(e ast.Expr, name string) bool {
	id, ok := e.(*ast.Ident)
	return ok && id.Name == name
}

// isField tells whether e is a field of recv, or a field of one: d.path,
// d.opts.path.
func isField(e ast.Expr, recv string) bool {
	sel, ok := e.(*ast.SelectorExpr)
	return ok && (isName(sel.X, recv) || isField(sel.X, recv))
}
