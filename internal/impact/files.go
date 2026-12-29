package impact

import (
	"bytes"
	"context"
	"fmt"
	"go/ast"
	"io"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"

	"golang.org/x/tools/go/packages"

	"github.com/shrukan/wayfinder/internal/tree"
)

// what a changed file that is not the module's Go code is to its tests
const (
	embedded   = "embedded"
	testdata   = "testdata"
	moduleFile = "module"
	otherFile  = "other"
)

const (
	warning = "warning"
	info    = "info"
)

// file is a changed file other than the module's Go code.
type file struct {
	*change
	path  string // relative to the module, with slashes
	abs   string
	kind  string
	level string // warning where a test is missing, or picking some is not enough
	note  string
	vars  []string // the variables that embed it
}

// embed is a //go:embed directive: the variable, the directory its patterns
// start from, and the patterns.
type embed struct {
	key      string
	dir      string
	patterns []string
}

// embeds are the directives above the variables d declares.
func embeds(p *packages.Package, d *ast.GenDecl) []embed {
	var out []embed
	for _, spec := range d.Specs {
		vs, ok := spec.(*ast.ValueSpec)
		if !ok {
			continue
		}

		doc := vs.Doc
		if doc == nil && !d.Lparen.IsValid() {
			doc = d.Doc
		}

		if doc == nil {
			continue
		}

		var patterns []string
		for _, c := range doc.List {
			if rest, ok := strings.CutPrefix(c.Text, "//go:embed"); ok {
				patterns = append(patterns, embedPatterns(rest)...)
			}
		}

		if len(patterns) > 0 {
			name := vs.Names[0].Pos()
			out = append(out, embed{
				key: keyOf(p.Fset, name), dir: filepath.Dir(p.Fset.Position(name).Filename), patterns: patterns,
			})
		}
	}

	return out
}

// embedPatterns reads the arguments of a directive, some of them maybe
// quoted as Go strings are.
func embedPatterns(args string) []string {
	var out []string
	for args = strings.TrimSpace(args); args != ""; args = strings.TrimSpace(args) {
		if q, err := strconv.QuotedPrefix(args); err == nil {
			if s, err := strconv.Unquote(q); err == nil {
				out = append(out, s)
			}

			args = args[len(q):]
			continue
		}

		word := strings.Fields(args)[0]
		out = append(out, word)
		args = args[len(word):]
	}

	return out
}

// holds tells whether e embeds the file abs: a pattern names it, or a
// directory it is in.
func (e embed) holds(abs string) bool {
	rel, err := filepath.Rel(e.dir, abs)
	if err != nil || strings.HasPrefix(rel, "..") {
		return false
	}

	for _, pattern := range e.patterns {
		pattern = path.Clean(strings.TrimPrefix(pattern, "all:"))
		if pattern == "." {
			return true
		}

		for p := filepath.ToSlash(rel); p != "."; p = path.Dir(p) {
			if ok, _ := path.Match(pattern, p); ok {
				return true
			}
		}
	}

	return false
}

// sortFiles splits what changed into the module's Go files and the rest.
func sortFiles(changed map[string]*change, root string, g *graph) (map[string]*change, []*file) {
	code := map[string]*change{}
	var rest []*file
	for abs, c := range changed {
		rel, err := filepath.Rel(root, abs)
		if err != nil {
			rel = abs
		}

		f := &file{change: c, abs: abs, path: filepath.ToSlash(rel), kind: otherFile, level: info}
		if strings.HasSuffix(abs, ".go") && isCode(f, g) {
			code[abs] = c
			continue
		}

		f.classify(g)
		rest = append(rest, f)
	}

	sort.Slice(rest, func(i, j int) bool { return rest[i].path < rest[j].path })
	return code, rest
}

// isCode tells whether a Go file is, or was, in one of the module's
// packages.
func isCode(f *file, g *graph) bool {
	if g != nil && g.files[f.abs] {
		return true
	}

	if !f.deleted || strings.HasPrefix(f.path, "../") {
		return false
	}

	// the go command passes over these directories
	for _, part := range strings.Split(path.Dir(f.path), "/") {
		if part == "testdata" || part == "vendor" || part != "." && strings.HasPrefix(part, ".") || strings.HasPrefix(part, "_") {
			return false
		}
	}

	return true
}

func (f *file) classify(g *graph) {
	if g != nil {
		for _, e := range g.embeds {
			if e.holds(f.abs) {
				f.vars = append(f.vars, e.key)
			}
		}
	}

	switch base := path.Base(f.path); {
	case len(f.vars) > 0:
		f.kind = embedded
	case f.testPkg() != "":
		f.kind = testdata
	case f.path == "go.mod", f.path == "go.sum", f.path == "vendor/modules.txt",
		(base == "go.work" || base == "go.work.sum") && strings.Trim(path.Dir(f.path), "./") == "":
		f.kind, f.level = moduleFile, warning
		f.note = "can affect any test: run go test ./..."
	case strings.HasSuffix(f.path, ".go"):
		f.note = "Go code outside the module's packages, or left out of this build"
	default:
		f.note = "no tests known for this file"
	}
}

// testPkg is the package whose testdata f is in, relative to the module, or
// "".
func (f *file) testPkg() string {
	if strings.HasPrefix(f.path, "../") {
		return ""
	}

	i := strings.Index("/"+f.path, "/testdata/")
	switch {
	case i < 0:
		return ""
	case i == 0:
		return "."
	}

	return f.path[:i-1]
}

// noteTests says how many tests reach an embedded file or testdata.
func (f *file) noteTests(what string, tests int) {
	f.note = what
	if tests == 0 {
		f.level = warning
		f.note += "; no test found that reaches it"
		return
	}

	f.note += fmt.Sprintf("; %d test%s", tests, plural(tests))
}

// how is what happened to f.
func (f *file) how() string {
	switch {
	case f.added:
		return added
	case f.deleted:
		return removed
	}

	return modified
}

// node is f in the tree. A binary file has nothing to show.
func (f *file) node() *tree.Node {
	n := &tree.Node{Label: f.path, Kind: "file", Detail: f.note, Badges: []string{f.how()}}
	if f.level == warning {
		n.Kind = "warnings"
	}

	if f.kind != otherFile {
		n.Badges = append(n.Badges, f.kind)
	}

	switch {
	case f.binary:
		n.Badges = append(n.Badges, "binary")
	case f.deleted:
		n.Old = &tree.Old{File: f.abs, Line: 1, End: max(f.oldLines, 1)}
	default:
		n.Loc = &tree.Loc{File: f.abs, Line: 1, Col: 1}
		if first := f.first(); first > 0 {
			n.Change = &tree.Loc{File: f.abs, Line: first, Col: 1}
		}
	}

	return n
}

// filesNode lists the files, warnings first.
func filesNode(files []*file) *tree.Node {
	files = append([]*file{}, files...)
	sort.SliceStable(files, func(i, j int) bool { return files[i].level == warning && files[j].level != warning })
	g := &tree.Node{Label: fmt.Sprintf("other files (%d)", len(files)), Kind: "group"}
	for i, f := range files {
		if i == maxReached {
			g.Children = append(g.Children, &tree.Node{Label: fmt.Sprintf("… and %d more", len(files)-i), Kind: "outside"})
			break
		}

		g.Children = append(g.Children, f.node())
	}

	return g
}

// fullSuite says why picked tests are not enough, or "".
func fullSuite(files []*file) string {
	var names []string
	for _, f := range files {
		if f.kind == moduleFile {
			names = append(names, f.path)
		}
	}

	if len(names) == 0 {
		return ""
	}

	return strings.Join(names, ", ") + " changed, which can affect any test: run go test ./..."
}

// binaries are the changed files git takes for binary, by path from top.
func binaries(ctx context.Context, top, base string) (map[string]bool, error) {
	out, err := git(ctx, top, "diff", "--numstat", "-z", "--no-ext-diff", "--no-renames", base)
	if err != nil {
		return nil, err
	}

	found := map[string]bool{}
	for _, line := range strings.Split(out, "\x00") {
		if rel, ok := strings.CutPrefix(line, "-\t-\t"); ok {
			found[rel] = true
		}
	}

	return found, nil
}

// looksBinary goes by what git does: a NUL byte near the start. What cannot
// be read has nothing to show either.
func looksBinary(name string) bool {
	st, err := os.Stat(name)
	if err != nil || !st.Mode().IsRegular() {
		return true
	}

	f, err := os.Open(name)
	if err != nil {
		return true
	}

	defer func() { _ = f.Close() }()
	head, err := io.ReadAll(io.LimitReader(f, 8000))
	return err != nil || bytes.IndexByte(head, 0) >= 0
}
