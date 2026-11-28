package sub

import (
	"context"
	"slices"

	"github.com/urfave/cli/v3"
)

// NewCommand builds `tool db`, setting its subcommands after the literal.
func NewCommand() *cli.Command {
	cmd := &cli.Command{
		Name: "db", Usage: "database tools", Deprecated: "use store",
		Flags: slices.Concat(newFormatter().Flags(), plugins.Flags()),
	}
	cmd.Commands = []*cli.Command{migrate, plugin()}
	return cmd
}

var migrate = &cli.Command{Name: "migrate", Action: (&runner{}).run}

type runner struct{}

func (r *runner) run(ctx context.Context, c *cli.Command) error { return nil }

// Plugins is only known at run time: the analysis cannot see behind it.
type Plugins interface {
	Command() *cli.Command
	Flags() []cli.Flag
}

// formatter keeps its flags in a field, filled as it is built: the field
// is followed like a variable.
type formatter struct{ flags []cli.Flag }

func newFormatter() *formatter {
	flags := []cli.Flag{
		&cli.StringFlag{Name: "format", Value: "text", Usage: "output format"},
		&cli.BoolFlag{Name: prefixed("plain"), Usage: "no decoration"},
		&cli.BoolFlag{Name: prefixed("wide"), Usage: "do not truncate"},
	}
	f := &formatter{flags: flags}
	f.flags = append(f.flags, &cli.BoolFlag{Name: "color", Usage: "colour the output"})
	return f
}

func (f *formatter) Flags() []cli.Flag { return f.flags }

// prefixed is how a builder may compute names: the names stay unknown here,
// but each literal is still its own flag.
var prefixed = func(s string) string { return "out-" + s }

var plugins Plugins

func plugin() *cli.Command { return plugins.Command() }
