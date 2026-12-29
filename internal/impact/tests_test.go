package impact

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// repo is a repository on main holding files, by name.
func repo(t *testing.T, files map[string]string) string {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}

	dir := t.TempDir()
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	for name, src := range files {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}

		if err := os.WriteFile(path, []byte(src), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	run(t, dir, "init", "-q", "-b", "main")
	run(t, dir, "add", ".")
	run(t, dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "start")
	return dir
}

// app calls the store through an interface only; Mem's Put has the same
// name, another signature, and must not be taken for an implementation.
var ifaceMod = map[string]string{
	"go.mod": "module example.com/m\n\ngo 1.24\n",
	"item/item.go": `package item

type Item struct{ Name string }
`,
	"store/store.go": `package store

import "example.com/m/item"

type base struct{}

func (base) Put(i item.Item, seen func(name string)) error { return nil }

// Disk gets Put from what it embeds.
type Disk struct{ base }

func (*Disk) Close() {}

type Mem struct{}

func (Mem) Put(name string) error { return nil }
func (Mem) Close()                {}

type Box[T any] struct{ v T }

func (b *Box[T]) Get() T { return b.v }
`,
	"app/app.go": `package app

import "example.com/m/item"

type Putter interface {
	Put(it item.Item, f func(string)) error
	Close()
}

type Getter[T any] interface{ Get() T }

func Save(p Putter) error { return p.Put(item.Item{}, nil) }

func Read(g Getter[int]) int { return g.Get() }
`,
	"app/app_test.go": `package app

import (
	"testing"

	"example.com/m/store"
)

func TestSave(t *testing.T) {
	if err := Save(&store.Disk{}); err != nil {
		t.Fatal(err)
	}
}

func TestRead(t *testing.T) {
	for _, name := range []string{"one", "two"} {
		t.Run(name, func(t *testing.T) {
			if got := Read(&store.Box[int]{}); got != 0 {
				t.Errorf("got %d", got)
			}
		})
	}
}

func TestOther(t *testing.T) {}

func BenchmarkSave(b *testing.B) { _ = Save(&store.Disk{}) }
`,
}

func testNames(d *Tests) string {
	var out []string
	for _, f := range d.Tests {
		out = append(out, f.Name+": "+f.Via)
	}

	return strings.Join(out, "\n")
}

func names(fs []Func) string {
	var out []string
	for _, f := range fs {
		out = append(out, f.Name)
	}

	return strings.Join(out, ", ")
}

func loadTests(t *testing.T, dir string, execute bool) *Tests {
	t.Helper()
	d, err := LoadTests(context.Background(), dir, "")
	if err != nil {
		t.Fatal(err)
	}

	if len(d.Warnings) > 0 {
		t.Fatalf("warnings: %v", d.Warnings)
	}

	if execute {
		if err := d.RunTests(context.Background()); err != nil {
			t.Fatal(err)
		}
	}

	return d
}

func TestThroughInterfaces(t *testing.T) {
	dir := repo(t, ifaceMod)
	edit(t, dir, "store/store.go", "func(name string)) error { return nil }", "func(name string)) error { return error(nil) }")
	edit(t, dir, "store/store.go", "func (Mem) Put(name string) error { return nil }", "func (Mem) Put(name string) error { return error(nil) }")
	d := loadTests(t, dir, false)
	if got, want := testNames(d), "TestSave: TestSave → Save ⇢ base.Put"; got != want {
		t.Errorf("tests:\n%s\nwant:\n%s", got, want)
	}

	if len(d.Untested) != 1 || d.Untested[0].Name != "Mem.Put" || d.Untested[0].Level != "warning" {
		t.Errorf("untested: %+v", d.Untested)
	}

	if want := "go test -run '^(TestSave)$' ./app"; d.Command != want {
		t.Errorf("command %s, want %s", d.Command, want)
	}
}

func TestRunFailing(t *testing.T) {
	dir := repo(t, ifaceMod)
	edit(t, dir, "store/store.go", "Get() T { return b.v }", "Get() T { return any(any(b.v).(int) + 1).(T) }")
	edit(t, dir, "store/store.go", "type Mem struct{}", "type Mem struct{ n int }")
	d := loadTests(t, dir, true)
	if got := names(d.Changed); got != "type Mem, Box.Get" {
		t.Errorf("changed: %s", got)
	}

	if len(d.Tests) != 1 || d.Tests[0].Name != "TestRead" || d.Tests[0].Result != "fail" {
		t.Errorf("tests: %+v", d.Tests)
	}

	r := d.Run
	if r.OK || r.Passed != 0 || r.Failed != 1 || len(r.Failures) != 2 {
		t.Fatalf("run: %+v", r)
	}

	f := r.Failures[0]
	if f.Test != "TestRead/one" || f.Package != "app" || f.File != "app/app_test.go" || f.Line != 19 ||
		strings.TrimSpace(f.Output) != "app_test.go:19: got 1" {
		t.Errorf("failure: %+v", f)
	}
}

func TestRunPassing(t *testing.T) {
	dir := repo(t, ifaceMod)
	edit(t, dir, "app/app.go", "error { return p.Put", "error { defer p.Close(); return p.Put")
	d := loadTests(t, dir, true)
	if !d.Run.OK || d.Run.Passed != 1 || len(d.Run.Failures) != 0 || d.Tests[0].Result != "pass" {
		t.Errorf("run: %+v, tests: %+v", d.Run, d.Tests)
	}
}

// what does not compile is one failure of its package, at the line
func TestRunBuildFails(t *testing.T) {
	dir := repo(t, ifaceMod)
	edit(t, dir, "app/app.go", "error { return p.Put", "error { defer p.Close(); return p.Put")
	d := loadTests(t, dir, false)
	edit(t, dir, "app/app.go", "return g.Get()", "return missing")
	if err := d.RunTests(context.Background()); err != nil {
		t.Fatal(err)
	}

	r := d.Run
	if r.OK || len(r.Failures) != 1 || r.Failures[0].Test != "" || r.Failures[0].File != "app/app.go" ||
		r.Failures[0].Line != 14 || !strings.Contains(r.Failures[0].Output, "undefined: missing") {
		t.Errorf("run: %+v", r)
	}
}

func TestNoAffectedTests(t *testing.T) {
	d := loadTests(t, repo(t, ifaceMod), true)
	if d.Command != "" || len(d.Tests) != 0 || !d.Run.OK {
		t.Errorf("%+v", d)
	}
}
