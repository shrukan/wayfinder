package impact

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// Result is how the tests went; the counts are of tests, not subtests.
type Result struct {
	OK       bool      `json:"ok"`
	Passed   int       `json:"passed"`
	Failed   int       `json:"failed"`
	Skipped  int       `json:"skipped"`
	Failures []Failure `json:"failures"`
}

// Failure is a test that failed, the innermost subtest, or a package that
// did not build or stopped (without Test).
type Failure struct {
	Package string `json:"package"`
	Test    string `json:"test,omitempty"`
	File    string `json:"file,omitempty"` // where it says it failed
	Line    int    `json:"line,omitempty"`
	Output  string `json:"output"`
}

// maxOutput is how many lines of a failure are kept: the first ones say
// what went wrong, a panic's end little.
const maxOutput = 60

// event is a line of `go test -json`.
type event struct {
	Action      string
	Package     string
	ImportPath  string // of build output
	Test        string
	Output      string
	FailedBuild string
}

// RunTests runs the tests found and notes how each went.
func (t *Tests) RunTests(ctx context.Context) error {
	t.Run = &Result{OK: true, Failures: []Failure{}}
	if len(t.args) == 0 {
		return nil
	}

	cmd := exec.CommandContext(ctx, "go", append([]string{"test", "-json"}, t.args...)...)
	cmd.Dir = t.Root
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	err := cmd.Run()
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		return fmt.Errorf("go test: %w", err)
	}

	if ctx.Err() != nil {
		return ctx.Err()
	}

	seen := t.read(out.Bytes())
	if err != nil && (seen == 0 || len(t.Run.Failures) == 0) {
		return fmt.Errorf("go test: %s", strings.TrimSpace(errb.String()+"\n"+err.Error()))
	}

	t.Run.OK = err == nil
	return nil
}

type testID struct{ pkg, test string }

// read takes in what go test printed, and says how many events it held.
func (t *Tests) read(out []byte) int {
	outputs := map[testID]*strings.Builder{}
	add := func(id testID, s string) {
		if outputs[id] == nil {
			outputs[id] = &strings.Builder{}
		}

		outputs[id].WriteString(s)
	}

	results := map[testID]string{}
	builds := map[string]string{} // package → the build that failed
	seen := 0
	r := bufio.NewReader(bytes.NewReader(out))
	for {
		line, err := r.ReadBytes('\n')
		var e event
		if json.Unmarshal(line, &e) == nil && e.Action != "" {
			seen++
			id := testID{e.Package, e.Test}
			switch e.Action {
			case "output":
				add(id, e.Output)
			case "build-output":
				add(testID{"build " + e.ImportPath, ""}, e.Output)
			case "pass", "fail", "skip":
				results[id] = e.Action
				if e.FailedBuild != "" {
					builds[e.Package] = e.FailedBuild
				}
			}
		}

		if err != nil {
			break
		}
	}

	// a test with a failing subtest failed because of it
	failed, inPkg := map[testID]bool{}, map[string]bool{}
	for id, res := range results {
		if res != "fail" || id.test == "" {
			continue
		}

		inPkg[id.pkg] = true
		for i := strings.LastIndexByte(id.test, '/'); i > 0; i = strings.LastIndexByte(id.test[:i], '/') {
			failed[testID{id.pkg, id.test[:i]}] = true
		}
	}

	for id, res := range results {
		if id.test != "" && !strings.Contains(id.test, "/") {
			switch res {
			case "pass":
				t.Run.Passed++
			case "fail":
				t.Run.Failed++
			case "skip":
				t.Run.Skipped++
			}
		}

		if res != "fail" || failed[id] || (id.test == "" && inPkg[id.pkg]) {
			continue
		}

		from := id
		if b := builds[id.pkg]; b != "" {
			from = testID{"build " + b, ""}
		}

		text := ""
		if outputs[from] != nil {
			text = outputs[from].String()
		}

		rel := relPkg(id.pkg, t.Module)
		f := Failure{Package: rel, Test: id.test, Output: clean(text)}
		f.File, f.Line = t.where(rel, f.Output)
		t.Run.Failures = append(t.Run.Failures, f)
	}

	sort.Slice(t.Run.Failures, func(i, j int) bool {
		a, b := t.Run.Failures[i], t.Run.Failures[j]
		if a.Package != b.Package {
			return a.Package < b.Package
		}

		return a.Test < b.Test
	})

	for i := range t.Tests {
		f := &t.Tests[i]
		pkg := t.Module
		if f.Package != "." {
			pkg += "/" + f.Package
		}

		f.Result = results[testID{pkg, f.Name}]
	}

	return seen
}

var framing = regexp.MustCompile(`^\s*(=== |--- (PASS|FAIL|SKIP)|PASS$|FAIL$|FAIL\t|ok  \t|exit status )`)

// clean is a test's output without the lines that only frame it.
func clean(out string) string {
	var lines []string
	for _, l := range strings.Split(strings.TrimRight(out, "\n"), "\n") {
		if !framing.MatchString(l) {
			lines = append(lines, l)
		}
	}

	if n := len(lines); n > maxOutput {
		lines = append(lines[:maxOutput], fmt.Sprintf("… %d more lines", n-maxOutput))
	}

	return strings.Join(lines, "\n")
}

var position = regexp.MustCompile(`(?m)^\s*(\S+\.go):(\d+)`)

// where is the first place output names: go test writes a file as in its
// package, the compiler as from where it runs.
func (t *Tests) where(pkg, output string) (string, int) {
	for _, m := range position.FindAllStringSubmatch(output, -1) {
		line, _ := strconv.Atoi(m[2])
		for _, rel := range []string{filepath.Join(pkg, m[1]), filepath.Clean(m[1])} {
			if _, err := os.Stat(filepath.Join(t.Root, rel)); err == nil && !filepath.IsAbs(rel) {
				return filepath.ToSlash(rel), line
			}
		}
	}

	return "", 0
}
