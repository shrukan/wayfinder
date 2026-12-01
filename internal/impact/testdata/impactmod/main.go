// A small program whose changes the test makes: what they touch.
package main

import (
	"context"
	"fmt"
	"os"

	"github.com/urfave/cli/v3"

	"example.com/impactmod/store"
)

func main() {
	cmd := &cli.Command{
		Name: "app",
		Commands: []*cli.Command{
			{Name: "run", Action: run},
			{Name: "list", Action: list},
		},
	}
	_ = cmd.Run(context.Background(), os.Args)
}

func run(ctx context.Context, c *cli.Command) error {
	return store.Save(key())
}

func list(ctx context.Context, c *cli.Command) error {
	fmt.Println(store.Names())
	return nil
}

func key() string { return "k" }
