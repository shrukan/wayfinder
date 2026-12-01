package store

import "testing"

func TestSave(t *testing.T) {
	_ = Save(t.TempDir() + "/x")
}
