// Package util has small helpers.
package util

import "strings"

// Clean trims a key.
func Clean(s string) string { return strings.TrimSpace(s) }
