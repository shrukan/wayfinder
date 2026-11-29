package pkggraph

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/shrukan/wayfinder/internal/golist"
)

const listOutput = `
{"ImportPath":"example.com/app","Name":"main","Dir":"/src/app","GoFiles":["main.go"],
 "Imports":["example.com/app/internal/store","fmt"],"Module":{"Path":"example.com/app","Main":true}}
{"ImportPath":"example.com/app/internal/store","Name":"store","Dir":"/src/app/internal/store",
 "GoFiles":["store.go","sql.go"],"Imports":["database/sql","github.com/lib/pq"],
 "Module":{"Path":"example.com/app","Main":true}}
{"ImportPath":"example.com/app/broken","Name":"broken","Dir":"/src/app/broken",
 "Imports":["example.com/app/internal/store"],"Module":{"Path":"example.com/app","Main":true},
 "Error":{"Err":"syntax error"}}
{"ImportPath":"github.com/lib/pq","Name":"pq","Dir":"/mod/pq","Module":{"Path":"github.com/lib/pq"}}
{"ImportPath":"fmt","Name":"fmt","Dir":"/goroot/src/fmt"}
`

func TestBuild(t *testing.T) {
	listed, err := golist.Decode(strings.NewReader(listOutput))
	if err != nil {
		t.Fatal(err)
	}

	g := Build(listed)

	if g.Module != "example.com/app" {
		t.Errorf("module = %q", g.Module)
	}

	want := []Package{
		{
			Path: "example.com/app", Name: "main", Dir: "/src/app",
			Imports:   []string{"example.com/app/internal/store"},
			Importers: []string{},
			Files:     []string{"/src/app/main.go"},
		},
		{
			Path: "example.com/app/broken", Name: "broken", Dir: "/src/app/broken",
			Imports:   []string{"example.com/app/internal/store"},
			Importers: []string{},
			Files:     []string{},
			Error:     "syntax error",
		},
		{
			Path: "example.com/app/internal/store", Name: "store", Dir: "/src/app/internal/store",
			Imports:   []string{},
			Importers: []string{"example.com/app", "example.com/app/broken"},
			Files:     []string{"/src/app/internal/store/store.go", "/src/app/internal/store/sql.go"},
		},
	}
	if !reflect.DeepEqual(g.Packages, want) {
		t.Errorf("packages:\n got %+v\nwant %+v", g.Packages, want)
	}
}

// TestLoad runs the real `go list` against a throwaway two-package module,
// starting in a subdirectory: the graph must still cover the whole module.
func TestLoad(t *testing.T) {
	dir := t.TempDir()
	write := func(name, body string) {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}

		if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("go.mod", "module example.com/m\n\ngo 1.22\n")
	write("main.go", "package main\n\nimport _ \"example.com/m/lib\"\n\nfunc main() {}\n")
	write("lib/lib.go", "package lib\n")

	g, err := Load(context.Background(), filepath.Join(dir, "lib"))
	if err != nil {
		t.Fatal(err)
	}

	if len(g.Packages) != 2 {
		t.Fatalf("got %d packages, want 2: %+v", len(g.Packages), g.Packages)
	}

	lib := g.Packages[1]
	if lib.Path != "example.com/m/lib" || !reflect.DeepEqual(lib.Importers, []string{"example.com/m"}) {
		t.Errorf("lib = %+v", lib)
	}
}
