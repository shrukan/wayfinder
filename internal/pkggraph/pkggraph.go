// Package pkggraph builds the import graph of the packages in a Go module,
// with a reverse index so callers can ask "who imports this package".
package pkggraph

import (
	"context"
	"path/filepath"
	"sort"

	"github.com/shrukan/wayfinder/internal/golist"
)

// Package is one package of the main module as wayfinder reports it.
// Imports and Importers only ever name other packages of the same module:
// the stdlib and third-party code are collapsed away.
type Package struct {
	Path      string   `json:"path"`
	Name      string   `json:"name"`
	Doc       string   `json:"doc,omitempty"`
	Dir       string   `json:"dir"`
	Imports   []string `json:"imports"`
	Importers []string `json:"importers"`
	Files     []string `json:"files"`
	Error     string   `json:"error,omitempty"`
}

// Graph is the JSON document the `pkgs` subcommand prints.
type Graph struct {
	Module   string    `json:"module"`
	Packages []Package `json:"packages"`
}

// Load builds the graph of the module that contains dir.
func Load(ctx context.Context, dir string) (*Graph, error) {
	root, err := golist.ModuleRoot(ctx, dir)
	if err != nil {
		return nil, err
	}

	listed, err := golist.List(ctx, root, false)
	if err != nil {
		return nil, err
	}

	return Build(listed), nil
}

// Build filters listed packages to the main module and links them up.
// Output is sorted so it stays stable across runs and diffs cleanly.
func Build(listed []golist.Package) *Graph {
	g := &Graph{Packages: []Package{}}
	inModule := map[string]*Package{}

	for _, lp := range listed {
		if lp.Module == nil || !lp.Module.Main {
			continue
		}

		g.Module = lp.Module.Path

		p := &Package{
			Path:      lp.ImportPath,
			Name:      lp.Name,
			Doc:       lp.Doc,
			Dir:       lp.Dir,
			Imports:   []string{},
			Importers: []string{},
			Files:     make([]string, 0, len(lp.GoFiles)),
		}
		for _, f := range lp.GoFiles {
			// absolute, so the editor can open them without knowing the root
			p.Files = append(p.Files, filepath.Join(lp.Dir, f))
		}

		if lp.Error != nil {
			p.Error = lp.Error.Err
		}

		p.Imports = append(p.Imports, lp.Imports...)
		inModule[p.Path] = p
	}

	for _, p := range inModule {
		kept := p.Imports[:0]
		for _, imp := range p.Imports {
			dep, ok := inModule[imp]
			if !ok {
				continue
			}

			kept = append(kept, imp)
			dep.Importers = append(dep.Importers, p.Path)
		}

		p.Imports = kept
	}

	for _, p := range inModule {
		sort.Strings(p.Imports)
		sort.Strings(p.Importers)
		g.Packages = append(g.Packages, *p)
	}

	sort.Slice(g.Packages, func(i, j int) bool { return g.Packages[i].Path < g.Packages[j].Path })
	return g
}
