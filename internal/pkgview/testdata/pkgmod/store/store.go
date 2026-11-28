// Package store keeps values by key, on disk or in memory.
//
// Pick one with Open.
package store

import (
	"errors"

	"example.com/pkgmod/util"
)

// ErrMissing is returned when a key is not there.
var ErrMissing = errors.New("store: missing key")

// MaxKey is the longest key a store takes.
const MaxKey = 64

// Mode says how a store writes.
type Mode int

// The modes a store can write in.
const (
	Lazy  Mode = iota // write when asked to flush
	Eager             // write on every put
)

// Store keeps values by key.
type Store interface {
	// Get returns the value of key.
	Get(key string) (string, error)
	Put(key, value string) error
}

// Options tune a store.
type Options struct {
	Sync bool // fsync after each write
}

// Disk keeps each key as a file.
type Disk struct {
	// Dir is where the files go.
	Dir  string `json:"dir"`
	puts int    // how many puts so far
	Options
}

// NewDisk returns a store that writes below dir.
func NewDisk(dir string) *Disk { return &Disk{Dir: dir} }

// Get reads key.
func (d *Disk) Get(key string) (string, error) { return d.path(key), ErrMissing }

// Put writes key.
func (d *Disk) Put(key, value string) error {
	d.puts++
	pending[key] = value
	_ = classify(key, 2)
	return nil
}

func (d *Disk) path(key string) string { return d.Dir + "/" + util.Clean(key) }

// Memory keeps values in a map.
type Memory map[string]string

// Get reads key.
func (m Memory) Get(key string) (string, error) { return m[key], nil }

// Put sets key.
func (m Memory) Put(key, value string) error {
	m[key] = value
	return nil
}

// Open picks a store by name: "disk" or "memory".
func Open(name string) (Store, error) {
	if name == "disk" {
		return NewDisk("/tmp"), nil
	}
	return Memory{}, nil
}

// Unused is used by nobody outside.
func Unused() {}
