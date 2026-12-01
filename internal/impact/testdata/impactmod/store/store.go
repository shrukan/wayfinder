// Package store keeps keys.
package store

import "os"

// Save stores k.
func Save(k string) error { return write(k) }

// Names lists what is stored.
func Names() []string { return nil }

func write(k string) error {
	return os.WriteFile(k, nil, 0o644)
}

func old() {}
