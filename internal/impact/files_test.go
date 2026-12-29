package impact

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var filesMod = map[string]string{
	"README.md":  "# m\n",
	"logo.png":   "\x89PNG\x00\x01",
	"m/go.mod":   "module example.com/m\n\ngo 1.24\n",
	"m/notes.md": "one\ntwo\nthree\n",
	"m/db/db.go": `package db

import (
	"embed"
	_ "embed"
)

//go:embed schema.sql
var schema string

var (
	//go:embed "pages" all:more/*.txt
	pages embed.FS

	//go:embed unused.txt
	unused string
)

func Schema() string { return schema }

func Page(name string) ([]byte, error) { return pages.ReadFile(name) }

func Unused() string { return unused }
`,
	"m/db/schema.sql":        "-- the keys\n-- of all\ncreate table a (b);\n",
	"m/db/pages/in/one.md":   "one\n",
	"m/db/more/a.txt":        "a\n",
	"m/db/unused.txt":        "u\n",
	"m/db/testdata/x.golden": "x\n",
	"m/db/testdata/src/x.go": "package broken\n",
	"m/db/db_test.go": `package db

import "testing"

func TestSchema(t *testing.T) { _ = Schema() }

func TestPage(t *testing.T) { _, _ = Page("") }
`,
	"m/app/app.go":           "package app\n\nimport \"example.com/m/db\"\n\nfunc Run() string { return db.Schema() }\n",
	"m/app/testdata/in.json": "{}\n",
}

func describeFiles(d *Tests) string {
	var out []string
	for _, f := range d.Files {
		out = append(out, fmt.Sprintf("%s %s %s %s: %s", f.File, f.Change, f.Kind, f.Level, f.Note))
	}

	return strings.Join(out, "\n")
}

func write(t *testing.T, dir, name, text string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestOtherFiles(t *testing.T) {
	for name, c := range map[string]struct {
		edit               func(dir string)
		files, tests, full string
	}{
		"embedded": {
			edit:  func(dir string) { write(t, dir, "m/db/schema.sql", "-- of all\ncreate table a (c);\n") },
			files: "db/schema.sql modified embedded info: embedded by var schema; 1 test",
			tests: "TestSchema: TestSchema → Schema ⇢ var schema ⇢ db/schema.sql",
		},
		"embedded in a directory, new": {
			edit: func(dir string) {
				write(t, dir, "m/db/pages/in/two.md", "two\n")
				write(t, dir, "m/db/more/b.txt", "b\n")
			},
			files: "db/more/b.txt new embedded info: embedded by var pages; 1 test\ndb/pages/in/two.md new embedded info: embedded by var pages; 1 test",
			tests: "TestPage: TestPage → Page ⇢ var pages ⇢ db/more/b.txt",
		},
		"embedded, without a test": {
			edit:  func(dir string) { write(t, dir, "m/db/unused.txt", "v\n") },
			files: "db/unused.txt modified embedded warning: embedded by var unused; no test found that reaches it",
		},
		"testdata, Go code in it too": {
			edit: func(dir string) {
				write(t, dir, "m/db/testdata/x.golden", "y\n")
				write(t, dir, "m/db/testdata/src/x.go", "package broken\n\nfunc F() {}\n")
			},
			files: "db/testdata/src/x.go modified testdata info: read by tests of db; 2 tests\n" +
				"db/testdata/x.golden modified testdata info: read by tests of db; 2 tests",
			tests: "TestSchema: TestSchema ⇢ db/testdata/src/x.go\nTestPage: TestPage ⇢ db/testdata/src/x.go",
		},
		"testdata without a test": {
			edit:  func(dir string) { write(t, dir, "m/app/testdata/in.json", "[]\n") },
			files: "app/testdata/in.json modified testdata warning: read by tests of app; no test found that reaches it",
		},
		"go.mod": {
			edit:  func(dir string) { write(t, dir, "m/go.mod", "module example.com/m\n\ngo 1.25\n") },
			files: "go.mod modified module warning: can affect any test: run go test ./...",
			full:  "go.mod changed, which can affect any test: run go test ./...",
		},
		"others, one outside the module": {
			edit: func(dir string) {
				write(t, dir, "README.md", "# n\n")
				write(t, dir, "logo.png", "\x89PNG\x00\x02")
				if err := os.Remove(filepath.Join(dir, "m/notes.md")); err != nil {
					t.Fatal(err)
				}
			},
			files: "../README.md modified other info: no tests known for this file\n" +
				"../logo.png modified other info: no tests known for this file\n" +
				"notes.md deleted other info: no tests known for this file",
		},
		"only outside the module": {
			edit:  func(dir string) { write(t, dir, "README.md", "# n\n") },
			files: "../README.md modified other info: no tests known for this file",
		},
	} {
		t.Run(name, func(t *testing.T) {
			dir := repo(t, filesMod)
			c.edit(dir)
			d := loadTests(t, filepath.Join(dir, "m"), false)
			if got := describeFiles(d); got != c.files {
				t.Errorf("files:\n%s\nwant:\n%s", got, c.files)
			}

			if got := testNames(d); got != c.tests {
				t.Errorf("tests:\n%s\nwant:\n%s", got, c.tests)
			}

			if d.FullSuite != c.full {
				t.Errorf("full suite: %q", d.FullSuite)
			}
		})
	}
}

// what the view can open: the first change, the old text of a deleted file,
// nothing for a binary one
func TestOtherFilesInTheTree(t *testing.T) {
	dir := repo(t, filesMod)
	write(t, dir, "m/notes.md", "one\ntwo\n3\n")
	write(t, dir, "logo.png", "\x89PNG\x00\x02")
	if err := os.Remove(filepath.Join(dir, "README.md")); err != nil {
		t.Fatal(err)
	}

	doc, err := Load(context.Background(), filepath.Join(dir, "m"), "")
	if err != nil {
		t.Fatal(err)
	}

	if len(doc.Roots) != 2 || !strings.Contains(doc.Roots[0].Label, "0 Go files and 3 others changed") {
		t.Fatalf("roots: %+v", doc.Roots)
	}

	for _, n := range doc.Roots[1].Children {
		switch n.Label {
		case "../README.md":
			if n.Loc != nil || n.Old == nil || n.Old.End != 1 {
				t.Errorf("deleted: %+v", n)
			}
		case "../logo.png":
			if n.Loc != nil || n.Old != nil || !strings.Contains(strings.Join(n.Badges, " "), "binary") {
				t.Errorf("binary: %+v", n)
			}
		case "notes.md":
			if n.Loc == nil || n.Change == nil || n.Change.Line != 3 {
				t.Errorf("modified: %+v", n)
			}
		default:
			t.Errorf("unexpected %s", n.Label)
		}
	}
}

// removed and added lines that look like file headers
func TestParseDiffHeadersInText(t *testing.T) {
	got := parseDiff("/r", `diff --git a/a.sql b/a.sql
--- a/a.sql
+++ b/a.sql
@@ -1 +1,2 @@
--- the keys
+++ the keys
+@@ -9 +9 @@
@@ -7,2 +8,0 @@ create
-x
-y
`)
	c := got["/r/a.sql"]
	if len(got) != 1 || c == nil {
		t.Fatalf("files: %v", got)
	}

	if len(c.lines) != 3 || !c.lines[1] || !c.lines[2] || !c.lines[9] || c.oldLines != 3 {
		t.Errorf("change: %+v", c)
	}
}
