// urfave/cli v3, wired across functions and packages: the root's commands
// are appended through a parameter from a slice another function returns.
package main

import (
	"context"
	"os"
	"slices"
	"strings"

	"github.com/urfave/cli/v3"

	"example.com/cmdsmod/v3app/sub"
	"example.com/libmod/libcmd"
)

func main() {
	root := &cli.Command{Name: "tool", Usage: "a v3 tool", Flags: slices.Concat(commonFlags, extraFlags())}
	register(root)
	_ = root.Run(context.Background(), os.Args)
}

func register(root *cli.Command) {
	root.Commands = append(root.Commands, commands()...)
}

func commands() []*cli.Command {
	return []*cli.Command{
		sub.NewCommand(),
		{Name: "version", Action: func(ctx context.Context, c *cli.Command) error { return printVersion() }},
		libcmd.NewCommand(),
		aspect("colour"),
		aspect("shape"),
		{Name: names[1], Usage: "named by index"},
	}
}

// aspect is one literal that becomes a command per call.
func aspect(name string) *cli.Command {
	return &cli.Command{Name: name, Usage: "the " + name + " aspect"}
}

var names = []string{"alpha", "beta"}

// commonFlags are shared, as a package-level list.
var commonFlags = []cli.Flag{
	&cli.StringFlag{Name: "endpoint", Value: "localhost:9000", Usage: "server to talk to", Sources: cli.EnvVars("TOOL_ENDPOINT")},
}

// extraFlags hands its list back through a named result.
func extraFlags() (flags []cli.Flag) {
	flags = []cli.Flag{
		&cli.IntFlag{Name: "retries", Value: 3, Sources: cli.NewValueSourceChain(cli.EnvVar("TOOL_RETRIES"), cli.File("/etc/tool/retries"))},
		&cli.BoolFlag{Name: "debug", Hidden: true},
		envFlag("TOOL_TOKEN", withName("token")),
		envFlag("TOOL_REGION"),
	}
	return
}

// envFlag builds a flag read from env, named by functional options: one
// literal for many flags, whose names only the calls tell apart.
func envFlag(env string, opts ...func(*flagOpts)) cli.Flag {
	fo := &flagOpts{name: strings.ToLower(env)}
	for _, o := range opts {
		o(fo)
	}
	if strings.HasSuffix(env, "_ENABLED") {
		return &cli.BoolFlag{Name: fo.name, Sources: cli.EnvVars(env)}
	}
	return &cli.StringFlag{Name: fo.name, Sources: cli.EnvVars(env)}
}

type flagOpts struct{ name string }

func withName(n string) func(*flagOpts) { return func(o *flagOpts) { o.name = n } }

func printVersion() error { return nil }
