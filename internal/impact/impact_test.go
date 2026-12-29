package impact

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/shrukan/wayfinder/internal/tree"
)

// testdata/impactmod is copied into a repository of its own: committed on
// main, then on a branch key changes in a commit, and, not committed yet,
// store's write changes, Count is new and old is gone. testdata/impact.golden
// holds the tree; UPDATE_GOLDEN=1 go test ./internal/impact writes what the
// test got.

func TestLoad(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}

	dir := t.TempDir()
	copyDir(t, "testdata/impactmod", dir)
	for k, v := range map[string]string{
		"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
		"GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com",
		"GIT_CONFIG_GLOBAL": os.DevNull, "GIT_CONFIG_NOSYSTEM": "1",
	} {
		t.Setenv(k, v)
	}

	run(t, dir, "init", "-q", "-b", "main")
	run(t, dir, "add", ".")
	run(t, dir, "commit", "-q", "-m", "start")
	run(t, dir, "checkout", "-q", "-b", "feature")
	edit(t, dir, "main.go", `return "k"`, `return "key"`)
	run(t, dir, "commit", "-q", "-am", "a longer key")
	edit(t, dir, "store/store.go", "return os.WriteFile(k, nil, 0o644)", "return os.WriteFile(k, []byte(k), 0o644)")
	edit(t, dir, "store/store.go", "func old() {}\n", "// Count is how many there are.\nfunc Count() int { return len(Names()) }\n")

	doc, err := Load(context.Background(), filepath.Join(dir, "store"), "")
	if err != nil {
		t.Fatal(err)
	}

	if len(doc.Warnings) > 0 {
		t.Errorf("warnings: %v", doc.Warnings)
	}

	var b strings.Builder
	for _, r := range doc.Roots {
		render(&b, r, 0, dir)
	}

	// the merge-base differs with every run
	got := "\n" + regexp.MustCompile(`at [0-9a-f]{7} `).ReplaceAllString(b.String(), "at BASE ")
	golden := filepath.Join("testdata", "impact.golden")
	if os.Getenv("UPDATE_GOLDEN") != "" {
		if err := os.WriteFile(golden, []byte(got), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	want, err := os.ReadFile(golden)
	if err != nil {
		t.Fatal(err)
	}

	if got != string(want) {
		t.Errorf("tree differs from %s (UPDATE_GOLDEN=1 to accept):\n%s", golden, got)
	}
}

// no change: one line that says so
func TestNoChanges(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}

	dir := t.TempDir()
	copyDir(t, "testdata/impactmod", dir)
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	run(t, dir, "init", "-q", "-b", "main")
	run(t, dir, "add", ".")
	run(t, dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "start")
	doc, err := Load(context.Background(), dir, "")
	if err != nil {
		t.Fatal(err)
	}

	if len(doc.Roots) != 1 || !strings.HasPrefix(doc.Roots[0].Label, "no Go changes in the module since main") {
		t.Errorf("roots = %+v", doc.Roots)
	}
}

// names with spaces and other letters than ASCII, tracked and not
func TestFileNames(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}

	dir := t.TempDir()
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	write := func(name, src string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(src), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	run(t, dir, "init", "-q", "-b", "main")
	write("a b.go", "package x\n")
	write("größe.go", "package x\n")
	run(t, dir, "add", ".")
	run(t, dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "start")
	write("a b.go", "package x\n\nfunc A() {}\n")
	write("größe.go", "package x\n\nfunc G() {}\n")
	write("new file.go", "package x\n")
	write("neue größe.go", "package x\n")

	got, _, err := changes(context.Background(), dir, "")
	if err != nil {
		t.Fatal(err)
	}

	for name, added := range map[string]bool{"a b.go": false, "größe.go": false, "new file.go": true, "neue größe.go": true} {
		c := got[filepath.Join(dir, name)]
		if c == nil || c.rel != name || c.added != added {
			t.Errorf("%s: %+v", name, c)
		}
	}

	if len(got) != 4 {
		t.Errorf("%d files, want 4: %v", len(got), got)
	}
}

func render(b *strings.Builder, n *tree.Node, depth int, dir string) {
	fmt.Fprintf(b, "%s%s [%s]", strings.Repeat("  ", depth), n.Label, n.Kind)
	if n.Detail != "" {
		fmt.Fprintf(b, " %s", n.Detail)
	}

	if len(n.Badges) > 0 {
		fmt.Fprintf(b, " {%s}", strings.Join(n.Badges, "; "))
	}

	if n.Loc != nil {
		rel, _ := filepath.Rel(dir, n.Loc.File)
		fmt.Fprintf(b, " @%s:%d", filepath.ToSlash(rel), n.Loc.Line)
	}

	b.WriteString("\n")
	for _, c := range n.Children {
		render(b, c, depth+1, dir)
	}
}

func run(t *testing.T, dir string, args ...string) {
	t.Helper()
	cmd := exec.Command("git", args...)
	cmd.Dir = dir
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
}

func edit(t *testing.T, dir, file, old, new string) {
	t.Helper()
	path := filepath.Join(dir, file)
	src, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}

	if !strings.Contains(string(src), old) {
		t.Fatalf("%s has no %q", file, old)
	}

	if err := os.WriteFile(path, []byte(strings.Replace(string(src), old, new, 1)), 0o644); err != nil {
		t.Fatal(err)
	}
}

func copyDir(t *testing.T, from, to string) {
	t.Helper()
	err := filepath.WalkDir(from, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}

		rel, _ := filepath.Rel(from, path)
		target := filepath.Join(to, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}

		src, err := os.ReadFile(path)
		if err != nil {
			return err
		}

		return os.WriteFile(target, src, 0o644)
	})
	if err != nil {
		t.Fatal(err)
	}
}
