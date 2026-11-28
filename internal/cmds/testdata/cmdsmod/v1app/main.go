// The urfave/cli v1 style: NewApp, then fields set one by one.
package main

import (
	"os"

	"github.com/urfave/cli"
)

func main() {
	app := cli.NewApp()
	app.Name = "legacy"
	app.Usage = "a v1 app"
	app.Flags = []cli.Flag{
		cli.StringFlag{Name: "lang, l", Value: "english", Usage: "language for the greeting", EnvVar: "APP_LANG,LEGACY_LANG"},
	}
	app.Commands = []cli.Command{
		{Name: "add", Aliases: []string{"a"}, Usage: "add a task", Action: add, Flags: []cli.Flag{cli.BoolFlag{Name: "force", Usage: "add even if it exists"}}},
		{
			Name:  "template",
			Usage: "manage templates",
			Subcommands: []cli.Command{
				{Name: "remove", Usage: "remove a template", Action: func(c *cli.Context) error { return remove(c) }},
			},
		},
	}
	_ = app.Run(os.Args)
}

func add(c *cli.Context) error    { return nil }
func remove(c *cli.Context) error { return nil }
