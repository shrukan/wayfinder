// A small program whose handler's calls run through an interface: for the
// call tree the Neovim side builds with gopls.
package main

import (
	"context"
	"fmt"
	"os"

	"github.com/urfave/cli/v3"
)

func main() {
	cmd := &cli.Command{Name: "flow", Commands: []*cli.Command{{Name: "run", Action: run}}}
	_ = cmd.Run(context.Background(), os.Args)
}

// run picks a store and saves one key in it. It is the handler of
// `flow run`.
func run(ctx context.Context, c *cli.Command) error {
	fmt.Println("start")
	store := pick(c.Bool("memory"))
	hooks = append(hooks, onSaved)
	return save(store, defaultKey)
}

// defaultKey is the key run saves.
const defaultKey = "x"

// hooks run after a save; onSaved is handed over as a value, not called.
var hooks []func(key string)

func onSaved(key string) {}

// Store is implemented twice; which one runs is decided at run time.
type Store interface{ Put(key string) error }

type memStore struct{}

func (memStore) Put(key string) error { return nil }

// diskStore keeps each key as a file.
type diskStore struct {
	dir  string // where the files go
	puts int
}

func (d *diskStore) Put(key string) error {
	d.puts++
	return write(d.dir, key)
}

// write creates an empty file named key in dir.
//
//go:noinline
func write(dir, key string) error { return os.WriteFile(dir+"/"+key, nil, 0o644) }

// pick chooses where to store: in memory or on disk.
func pick(memory bool) Store {
	if memory {
		return memStore{}
	}
	return &diskStore{dir: os.TempDir()}
}

// save stores key in s.
func save(s Store, key string) error { return s.Put(key) }
