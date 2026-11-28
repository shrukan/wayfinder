// The urfave/cli v2 style: an App literal with nested command literals.
package main

import (
	"os"

	"github.com/urfave/cli/v2"
)

func main() {
	app := &cli.App{
		Name:  "greet",
		Usage: "say hi",
		Commands: []*cli.Command{
			{
				Name: "hello", Usage: "say hello", Action: hello, Hidden: true,
				ArgsUsage:   "[who]",
				Description: "hello greets who, or the world.",
				Flags: []cli.Flag{
					&cli.StringFlag{Name: "greeting", Aliases: []string{"g"}, Value: "hi", EnvVars: []string{"GREETING"}, Required: true},
				},
			},
			{Name: "team", Subcommands: []*cli.Command{newMember()}},
		},
	}
	_ = app.Run(os.Args)
}

func newMember() *cli.Command { return &cli.Command{Name: "member", Action: member} }

func hello(c *cli.Context) error  { return nil }
func member(c *cli.Context) error { return nil }
