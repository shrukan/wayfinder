package impact

import (
	"context"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// Tests is what the tests command prints: the tests to run for the changes,
// for a program (or an LLM) to read. Files are relative to Root.
type Tests struct {
	Module   string     `json:"module"`
	Root     string     `json:"root"`
	Since    string     `json:"since"` // the ref compared with
	Base     string     `json:"base"`  // the commit the branch left it at
	Changed  []Func     `json:"changed"`
	Files    []File     `json:"files"` // the changed files that are not the module's Go code
	Tests    []TestFunc `json:"tests"`
	Untested []Untested `json:"untested"`
	// what runs Tests, in Root; empty without any
	Command string `json:"command"`
	// why Tests are not enough, where they are not
	FullSuite string   `json:"full_suite,omitempty"`
	Limits    string   `json:"limits"`
	Warnings  []string `json:"warnings,omitempty"`
	Run       *Result  `json:"run,omitempty"`

	args []string
}

// Func is a function, or another declaration, that changed.
type Func struct {
	Name    string `json:"name"`    // Disk.Get, or type Disk, var ErrFull, const Max
	Package string `json:"package"` // relative to the module, "." for its root
	File    string `json:"file,omitempty"`
	Line    int    `json:"line,omitempty"`
	Change  string `json:"change,omitempty"` // new, modified or deleted
}

// File is a changed file that is not the module's Go code.
type File struct {
	File   string `json:"file"`
	Change string `json:"change"` // new, modified or deleted
	Kind   string `json:"kind"`   // embedded, testdata, module (go.mod, …) or other
	Level  string `json:"level"`  // warning or info
	Note   string `json:"note"`
}

// Untested is a changed function no test reaches: a warning, or only info
// where that matters less, and why.
type Untested struct {
	Func
	Level string `json:"level"`         // warning or info
	Why   string `json:"why,omitempty"` // unexported, getter or setter
}

// TestFunc is a test that reaches a change, and how.
type TestFunc struct {
	Func
	Via string `json:"via"`
	// pass, fail or skip once run; empty where it did not get to run
	Result string `json:"result,omitempty"`
}

const limits = "Tests are found by following calls and uses in the source. → marks a call, ⇢ what may reach the " +
	"change: a call through an interface, or a use of a function, type, variable or constant. Not followed: " +
	"reflection (but methods named in templates in Go code), other processes, and files that tests or code open by path outside testdata. " +
	"These tests are a quick first check: run the full suite before relying on the change."

// maxPattern keeps -run below what a single argument may hold on Linux.
const maxPattern = 100_000

// LoadTests finds the tests that reach what changed since ref, in the
// module that contains dir; ref "" is the default branch.
func LoadTests(ctx context.Context, dir, ref string) (*Tests, error) {
	a, err := analyze(ctx, dir, ref)
	if err != nil {
		return nil, err
	}

	out := &Tests{
		Module: a.module, Root: a.root, Since: a.since.ref, Base: a.since.base, Limits: limits, Warnings: a.warnings,
		Changed: []Func{}, Files: []File{}, Tests: []TestFunc{}, Untested: []Untested{},
	}
	r := &reached{}
	if a.graph != nil {
		r = a.reached() // notes the tests of files too
	}

	for _, f := range a.others {
		out.Files = append(out.Files, File{File: f.path, Change: f.how(), Kind: f.kind, Level: f.level, Note: f.note})
	}

	out.FullSuite = fullSuite(a.others)

	for _, c := range append(append([]*changedFn{}, a.changed...), a.deleted...) {
		f := a.describe(c.fn)
		f.Change = c.how
		out.Changed = append(out.Changed, f)
	}

	for _, f := range r.untested {
		u := Untested{Func: a.describe(f), Level: "warning", Why: f.minor()}
		if u.Why != "" {
			u.Level = "info"
		}

		out.Untested = append(out.Untested, u)
	}

	// the warnings first
	sort.SliceStable(out.Untested, func(i, j int) bool { return out.Untested[i].Why == "" && out.Untested[j].Why != "" })

	var tests []*fn
	for k := range r.tests {
		if f := a.graph.fns[k]; f.runs() {
			tests = append(tests, f)
		}
	}

	sortFns(tests)
	names, pkgs := map[string]bool{}, map[string]bool{}
	for _, f := range tests {
		out.Tests = append(out.Tests, TestFunc{Func: a.describe(f), Via: r.tests[f.key]})
		names[f.name] = true
		if f.pkg == "." {
			pkgs["."] = true
		} else {
			pkgs["./"+f.pkg] = true
		}
	}

	if len(tests) == 0 {
		return out, nil
	}

	pattern := "^(" + strings.Join(sorted(names), "|") + ")$"
	if len(pattern) < maxPattern {
		out.args = []string{"-run", pattern}
	}

	out.args = append(out.args, sorted(pkgs)...)
	out.Command = "go test"
	for _, arg := range out.args {
		out.Command += " " + quote(arg)
	}

	return out, nil
}

// describe is f as the tests command prints it.
func (a *analysis) describe(f *fn) Func {
	out := Func{Name: f.title(), Package: f.pkg}
	if f.loc != nil {
		out.Line = f.loc.Line
		if rel, err := filepath.Rel(a.root, f.loc.File); err == nil {
			out.File = filepath.ToSlash(rel)
		}
	}

	return out
}

func sorted(set map[string]bool) []string {
	out := make([]string, 0, len(set))
	for s := range set {
		out = append(out, s)
	}

	sort.Strings(out)
	return out
}

var plain = regexp.MustCompile(`^[\w./@%+=:,-]+$`)

// quote is arg as a shell takes it.
func quote(arg string) string {
	if plain.MatchString(arg) {
		return arg
	}

	return "'" + strings.ReplaceAll(arg, "'", `'\''`) + "'"
}
