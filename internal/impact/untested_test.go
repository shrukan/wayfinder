package impact

import (
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestIsAccessor(t *testing.T) {
	for src, want := range map[string]bool{
		"func (d *D) Path() string { return d.path }":                true,
		"func (d *D) Path() string { return d.opts.path }":           true,
		"func (d *D) SetPath(p string) { d.path = p }":               true,
		"func (d *D) WithPath(p string) *D { d.path = p; return d }": true,
		"func (d *D) Path() string { return clean(d.path) }":         false,
		"func (d *D) Full() string { return d.dir + d.name }":        false,
		"func (d *D) Add(n int) { d.n += n }":                        false,
		"func (d *D) SetPath(p string) { d.path = other }":           false,
		"func (d *D) SetPath(p string) { d.path = p; d.save() }":     false,
		"func (d *D) At(i int) string { return d.path }":             false,
		"func (d *D) Me() *D { return d }":                           false,
		"func (D) Kind() string { return kind }":                     false,
		"func Version() string { return version }":                   false,
	} {
		f, err := parser.ParseFile(token.NewFileSet(), "", "package p\n"+src, 0)
		if err != nil {
			t.Fatal(err)
		}

		if got := isAccessor(f.Decls[0].(*ast.FuncDecl)); got != want {
			t.Errorf("%s: %v", src, got)
		}
	}
}

func TestExported(t *testing.T) {
	for name, want := range map[string]bool{"Load": true, "Disk.Get": true, "load": false, "disk.Get": false, "Disk.get": false} {
		if got := exported(name); got != want {
			t.Errorf("%s: %v", name, got)
		}
	}
}

// nothing is left out: what matters less comes after, saying why
func TestUntestedLevels(t *testing.T) {
	dir := repo(t, ifaceMod)
	if err := os.WriteFile(filepath.Join(dir, "store", "new.go"), []byte(`package store

type Crate struct{ n int }

func help() int { return 1 + 1 }

func (b *Crate) N() int { return b.n }

func (b *Crate) Fill() { b.n = help() }
`), 0o644); err != nil {
		t.Fatal(err)
	}

	var got []string
	for _, u := range loadTests(t, dir, false).Untested {
		got = append(got, strings.TrimSpace(u.Name+" "+u.Level+" "+u.Why))
	}

	want := "Crate.Fill warning, help info unexported, Crate.N info getter or setter"
	if s := strings.Join(got, ", "); s != want {
		t.Errorf("untested: %s, want %s", s, want)
	}
}
