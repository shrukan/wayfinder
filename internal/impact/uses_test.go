package impact

import (
	"strings"
	"testing"
)

// what reaches a function without calling it, and what uses the rest
var usesMod = map[string]string{
	"go.mod": "module example.com/u\n\ngo 1.24\n",
	"web/web.go": `package web

import (
	"fmt"
	"net/http"
	"time"
)

const Timeout = 3 * time.Second

const (
	Red = iota
	Green
	Blue
)

type Config struct {
	Name string
	Size int
}

var Default = Config{Name: "x"}

type level int

func (l level) String() string { return "level" }

type page struct{}

func (page) ServeHTTP(w http.ResponseWriter, r *http.Request) {}

func hello(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "hello") }

func Mux() *http.ServeMux {
	m := http.NewServeMux()
	m.HandleFunc("/", hello)
	return m
}

func Pages() http.Handler { return page{} }

func Wait() time.Duration { return Timeout }

func Paint() int { return Blue }

func Size(c Config) int { return c.Size }

func Label() string { return fmt.Sprint(level(1)) }

func Named() string { return Default.Name }
`,
	"web/web_test.go": `package web

import (
	"os"
	"testing"
)

func setup() {}

func TestMain(m *testing.M) { setup(); os.Exit(m.Run()) }

func TestMux(t *testing.T)   { Mux() }
func TestPages(t *testing.T) { Pages() }
func TestWait(t *testing.T)  { Wait() }
func TestPaint(t *testing.T) { Paint() }
func TestSize(t *testing.T)  { Size(Config{}) }
func TestLabel(t *testing.T) { Label() }
func TestNamed(t *testing.T) { Named() }
func TestNone(t *testing.T)  {}
`,
	"page/page.go": `package page

import (
	"io"
	"text/template"
)

type item struct{ parts []string }

func (i item) Parts() []string { return i.parts }

func (i item) Rest() []string { return i.parts }

const layout = ` + "`{{/* a list */}}{{range $i, $p := .Parts}}{{$p}}{{end}} not .Rest`" + `

func Render(w io.Writer) error {
	return template.Must(template.New("").Parse(layout)).Execute(w, any(item{}))
}
`,
	"page/page_test.go": `package page

import (
	"io"
	"testing"
)

func TestRender(t *testing.T) { _ = Render(io.Discard) }
`,
	"cli/root.go": `package cli

type command struct {
	run  func()
	subs []*command
}

func (c *command) add(s *command) { c.subs = append(c.subs, s) }

var root = &command{}

func Execute() { root.subs[0].run() }
`,
	"cli/serve.go": `package cli

var serve = &command{run: runServe}

func init() { root.add(serve) }

func runServe() {}
`,
	"cli/cli_test.go": `package cli_test

import (
	"testing"

	"example.com/u/cli"
)

func TestExecute(t *testing.T) { cli.Execute() }
func TestElse(t *testing.T)    {}
`,
}

func TestUses(t *testing.T) {
	const all = "TestMux TestPages TestWait TestPaint TestSize TestLabel TestNamed TestNone"
	for _, c := range []struct{ name, file, old, new, want string }{
		{"a handler passed on", "web/web.go", `"hello") }`, `"hi") }`, "TestMux"},
		{"a method net/http calls", "web/web.go", "r *http.Request) {}", "r *http.Request) { _ = r }", "TestPages"},
		{"a String method", "web/web.go", `return "level"`, `return "l"`, "TestLabel"},
		{"a constant", "web/web.go", "3 * time", "4 * time", "TestWait"},
		{"a constant above in iota", "web/web.go", "Red = iota", "Red = iota + 1", "TestPaint"},
		{"a constant put between", "web/web.go", "\tGreen\n", "\tGreen\n\tTeal\n", "TestPaint"},
		// Default is a Config, so what uses Default may see it too
		{"a struct's field", "web/web.go", "Size int\n", "Size int64\n", "TestSize TestNamed"},
		{"a variable's value", "web/web.go", `Name: "x"`, `Name: "y"`, "TestNamed"},
		{"a command added in init", "cli/serve.go", "func runServe() {}", "func runServe() { _ = 1 }", "TestExecute"},
		{"what TestMain calls", "web/web_test.go", "func setup() {}", "func setup() { _ = 1 }", all},
		{"a method a template calls", "page/page.go", "Parts() []string { return", "Parts() []string { _ = 1; return", "TestRender"},
		{"a method only its text names", "page/page.go", "Rest() []string { return", "Rest() []string { _ = 1; return", ""},
		{"a comment", "web/web.go", "const Timeout", "// Timeout is long.\nconst Timeout", ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir := repo(t, usesMod)
			edit(t, dir, c.file, c.old, c.new)
			d, err := LoadTests(t.Context(), dir, "")
			if err != nil {
				t.Fatal(err)
			}

			var got []string
			for _, f := range d.Tests {
				got = append(got, f.Name)
			}

			if strings.Join(got, " ") != c.want {
				t.Errorf("changed %s: tests %v, want %s\n%s", names(d.Changed), got, c.want, testNames(d))
			}
		})
	}
}

func TestIsTest(t *testing.T) {
	for name, want := range map[string]bool{
		"Test": true, "TestX": true, "Test_x": true, "TestÄ": true, "ExampleFoo": true, "FuzzX": true,
		"TestMain": false, "Testing": false, "setup": false,
	} {
		if isTest(name) != want {
			t.Errorf("isTest(%s) = %v", name, !want)
		}
	}
}
