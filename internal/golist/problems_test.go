package golist

import (
	"strings"
	"testing"

	"golang.org/x/tools/go/packages"
)

func TestProblems(t *testing.T) {
	const tooNew = "package requires newer Go version go1.27 (application built with go1.26)"
	pkgs := []*packages.Package{
		{Errors: []packages.Error{{Pos: "a.go:3:1", Msg: "undefined: x"}, {Pos: "a.go:1:1", Msg: tooNew}}},
		{Errors: []packages.Error{{Pos: "b.go:1:1", Msg: tooNew}, {Pos: "a.go:3:1", Msg: "undefined: x"}}},
	}
	got := Problems(pkgs)
	if len(got) != 2 || got[1] != "a.go:3:1: undefined: x" {
		t.Fatalf("problems: %q", got)
	}

	for _, want := range []string{"built with go1.26", "needs go1.27,", "GOTOOLCHAIN=go1.27.0 "} {
		if !strings.Contains(got[0], want) {
			t.Errorf("%q is not in %q", want, got[0])
		}
	}

	if got := Problems(pkgs[:0]); got != nil {
		t.Errorf("without errors: %q", got)
	}
}
