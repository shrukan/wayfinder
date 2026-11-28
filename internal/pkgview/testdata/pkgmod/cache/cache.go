// Package cache puts a store behind a cache.
package cache

import "example.com/pkgmod/store"

// Cache wraps a store.
type Cache struct{ s store.Store }

// New opens the named store.
func New(name string) (*Cache, error) {
	s, err := store.Open(name)
	return &Cache{s: s}, err
}
