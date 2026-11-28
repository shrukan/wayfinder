// Package libcmd is a library module that builds commands for programs to
// mount, as CLI toolkits often do.
package libcmd

import (
	"context"

	"github.com/urfave/cli/v3"
)

// NewCommand is mounted by the program in cmdsmod.
func NewCommand() *cli.Command {
	return &cli.Command{
		Name:     "lib",
		Usage:    "commands a library provides",
		Commands: []*cli.Command{{Name: "sync", Action: sync}},
	}
}

// Example is built here but mounted by no program: it is not part of one.
func Example() *cli.Command { return &cli.Command{Name: "example"} }

func sync(ctx context.Context, c *cli.Command) error { return nil }
