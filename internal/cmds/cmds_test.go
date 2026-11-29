package cmds

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shrukan/wayfinder/internal/tree"
)

// testdata/cmdsmod uses the real libraries, in the styles their own docs
// show, plus wiring a plain walk over nested literals would miss: across
// functions and packages, into a library module (testdata/libmod, whose
// unmounted Example must not show up), names computed from constants, and
// flags in each library's spelling: v1's "name, alias" and EnvVar list, v2's
// EnvVars, v3's Sources and lists shared through variables, functions and
// slices.Concat, helpers that build one flag per call with a computed name
// (labelled by the call, with its own arguments), struct fields, and cobra's
// pflag calls, persistent sets, a FlagSet held
// in a variable and MarkFlagRequired.
const want = `
command tool — a v3 tool [urfave/cli v3] @v3app/main.go:18
  flags flags (5)
    flag --endpoint — server to talk to [string, ="localhost:9000", $TOOL_ENDPOINT] @v3app/main.go:47
    flag --retries [int, =3, $TOOL_RETRIES, file:/etc/tool/retries] @v3app/main.go:53
    flag --debug [bool, hidden] @v3app/main.go:54
    flag ‹envFlag("TOOL_TOKEN", withName("token"))› [bool|string, $TOOL_TOKEN] @v3app/main.go:55
    flag ‹envFlag("TOOL_REGION")› [bool|string, $TOOL_REGION] @v3app/main.go:56
  command db — database tools [deprecated] @v3app/sub/sub.go:12
    flags flags (5)
      flag --format — output format [string, ="text"] @v3app/sub/sub.go:38
      flag prefixed("plain") — no decoration [bool] @v3app/sub/sub.go:39
      flag prefixed("wide") — do not truncate [bool] @v3app/sub/sub.go:40
      flag --color — colour the output [bool] @v3app/sub/sub.go:43
      unresolved plugins.Flags() — flags wayfinder could not follow @v3app/sub/sub.go:14
    command migrate @v3app/sub/sub.go:20
      handler (*runner).run @v3app/sub/sub.go:24
    unresolved plugin() — subcommands wayfinder could not follow @v3app/sub/sub.go:16
  command version @v3app/main.go:30
    handler func literal → main.printVersion @v3app/main.go:78
  command lib — commands a library provides @../libmod/libcmd/libcmd.go:13
    command sync @../libmod/libcmd/libcmd.go:16
      handler libcmd.sync @../libmod/libcmd/libcmd.go:23
  command {colour, shape} — {the colour aspect, the shape aspect} @v3app/main.go:40
  command beta — named by index @v3app/main.go:34
command site — a static site generator [cobra] @cobraapp/main.go:8
  flags flags (1)
    flag --verbose — log more [bool, persistent] @cobraapp/main.go:22
  command serve (server) — run a server @cobraapp/main.go:10 doc="usage: serve [flags]\n\nserve runs the site's server until it is stopped."
    handler main.runServe @cobraapp/main.go:38
    flags flags (2)
      flag --addr, -a — address to listen on [string, =":8080", required] @cobraapp/main.go:21
      flag --workers — worker count [int, =4] @cobraapp/main.go:24
    command status @cobraapp/main.go:27
      handler func literal → main.status @cobraapp/main.go:40
  command version @cobraapp/main.go:31
    handler main.printVersion @cobraapp/main.go:39
command legacy — a v1 app [urfave/cli v1] @v1app/main.go:11
  flags flags (1)
    flag --lang, -l — language for the greeting [string, ="english", $APP_LANG, $LEGACY_LANG] @v1app/main.go:15
  command add (a) — add a task @v1app/main.go:18
    handler main.add @v1app/main.go:30
    flags flags (1)
      flag --force — add even if it exists [bool] @v1app/main.go:18
  command template — manage templates @v1app/main.go:19
    command remove — remove a template @v1app/main.go:23
      handler func literal → main.remove @v1app/main.go:31
command greet — say hi [urfave/cli v2] @v2app/main.go:11
  command hello — say hello [hidden] @v2app/main.go:15 doc="arguments: [who]\n\nhello greets who, or the world."
    handler main.hello @v2app/main.go:31
    flags flags (1)
      flag --greeting, -g [string, ="hi", $GREETING, required] @v2app/main.go:20
  command team @v2app/main.go:23
    command member @v2app/main.go:29
      handler main.member @v2app/main.go:32
command flow [urfave/cli v3] @flowapp/main.go:14
  command run @flowapp/main.go:14
    handler main.run @flowapp/main.go:20
`

func TestLoad(t *testing.T) {
	dir, err := filepath.Abs("testdata/cmdsmod")
	if err != nil {
		t.Fatal(err)
	}

	// start in a subdirectory: the tree must cover the whole module
	doc, err := Load(context.Background(), filepath.Join(dir, "v3app", "sub"))
	if err != nil {
		t.Fatal(err)
	}

	if len(doc.Warnings) > 0 {
		t.Errorf("warnings: %v", doc.Warnings)
	}

	if doc.Module != "example.com/cmdsmod" {
		t.Errorf("module = %q", doc.Module)
	}

	var b strings.Builder
	for _, r := range doc.Roots {
		render(&b, r, 0, dir)
	}

	if got := "\n" + b.String(); got != want {
		t.Errorf("tree:\n%s\nwant:\n%s", got, want)
	}
}

func render(b *strings.Builder, n *tree.Node, depth int, root string) {
	fmt.Fprintf(b, "%s%s %s", strings.Repeat("  ", depth), n.Kind, n.Label)
	if n.Detail != "" {
		fmt.Fprintf(b, " — %s", n.Detail)
	}

	if len(n.Badges) > 0 {
		fmt.Fprintf(b, " [%s]", strings.Join(n.Badges, ", "))
	}

	if n.Loc != nil {
		rel, _ := filepath.Rel(root, n.Loc.File)
		fmt.Fprintf(b, " @%s:%d", filepath.ToSlash(rel), n.Loc.Line)
	}

	if n.Doc != "" {
		fmt.Fprintf(b, " doc=%q", n.Doc)
	}

	b.WriteString("\n")
	for _, c := range n.Children {
		render(b, c, depth+1, root)
	}
}
