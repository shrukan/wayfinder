package golist

import (
	"fmt"
	"regexp"
	"strings"

	"golang.org/x/tools/go/packages"
)

// newer is what the type checker says of each file of a package that needs a
// newer Go than this program was built with.
var newer = regexp.MustCompile(`package requires newer Go version (go[\w.]+) \(application built with (go[\w.]+)\)`)

// Problems are the errors loading pkgs met, each once. That this program is
// built with too old a Go is said once, and first: the other errors may
// come from it.
func Problems(pkgs []*packages.Package) []string {
	var out []string
	var old string
	seen := map[string]bool{}
	for _, p := range pkgs {
		for _, e := range p.Errors {
			msg := e.Error()
			if m := newer.FindStringSubmatch(msg); m != nil {
				old = tooOld(m[1], m[2])
				continue
			}

			if !seen[msg] {
				seen[msg] = true
				out = append(out, msg)
			}
		}
	}

	if old != "" {
		out = append([]string{old}, out...)
	}

	return out
}

func tooOld(needs, built string) string {
	toolchain := needs
	if strings.Count(needs, ".") == 1 {
		toolchain += ".0" // the name of a language version's first release
	}

	return fmt.Sprintf("wayfinder-go is built with %s and this module needs %s, so results may be incomplete: "+
		"update Go and rebuild it (`:Lazy build wayfinder`), or run `GOTOOLCHAIN=%s go install ./cmd/wayfinder-go` "+
		"in the plugin's directory", built, needs, toolchain)
}
