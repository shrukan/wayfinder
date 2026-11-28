package main

import (
	"errors"
	"fmt"

	"example.com/pkgmod/store"
)

func main() {
	d := store.NewDisk("/var/lib/app")
	fmt.Println(d.Dir, store.MaxKey, store.Eager)
	var s store.Store = d
	if _, err := s.Get("k"); errors.Is(err, store.ErrMissing) {
		s, _ = store.Open("memory")
	}
	_ = store.NewDisk("/tmp")
	_ = s.Put("k", "v")
}
