// Package tree is the one JSON shape every tree view prints: nodes with a
// label, a kind and a source location. The Neovim viewer renders any of them
// with the same code, so a new view needs no new UI.
package tree

import "go/token"

// Doc is the document a tree view prints.
type Doc struct {
	View     string   `json:"view"`
	Module   string   `json:"module"`
	Roots    []*Node  `json:"roots"`
	Warnings []string `json:"warnings,omitempty"`
	// the commit an impact compares with: what changed files were there
	Base string `json:"base,omitempty"`
}

// Node is one entry of a tree.
type Node struct {
	Label  string   `json:"label"`
	Kind   string   `json:"kind"`
	Detail string   `json:"detail,omitempty"`
	Doc    string   `json:"doc,omitempty"` // longer text, for a closer look
	Sig    string   `json:"sig,omitempty"` // a function's short signature
	Loc    *Loc     `json:"loc,omitempty"`
	Badges []string `json:"badges,omitempty"`
	// the package it is declared in, by name (a command: where to look)
	Pkg string `json:"pkg,omitempty"`
	// what to run to fill it in when it is first opened: the arguments of
	// wayfinder-go, as ["pkg", "<import path>"]; its children are then the
	// result's root's children (one root) or its roots
	Expand []string `json:"expand,omitempty"`
	// entries that go below what Expand fills in, once it has: the packages
	// below a package's directory
	More []*Node `json:"more,omitempty"`
	// an interface or one of its methods: what opens below it are its
	// implementations, which the viewer asks gopls for
	Interface bool `json:"interface,omitempty"`
	// the first line that changed in it: where to look first
	Change *Loc `json:"change,omitempty"`
	// where it was at the document's base, for one that is gone since
	Old      *Old    `json:"old,omitempty"`
	Children []*Node `json:"children,omitempty"`
}

// Loc is a source position; Line and Col count from 1.
type Loc struct {
	File string `json:"file"`
	Line int    `json:"line"`
	Col  int    `json:"col"`
}

// Old is where a deleted declaration was: its first and last line.
type Old struct {
	File string `json:"file"`
	Line int    `json:"line"`
	End  int    `json:"end"`
}

// At converts a position, returning nil when it is unknown.
func At(fset *token.FileSet, pos token.Pos) *Loc {
	if !pos.IsValid() {
		return nil
	}

	p := fset.Position(pos)
	return &Loc{File: p.Filename, Line: p.Line, Col: p.Column}
}
