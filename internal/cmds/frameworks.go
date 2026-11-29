package cmds

import "strings"

// framework describes how one CLI library spells a command. The field names
// come from the libraries' public types: urfave/cli v1.22, v2.27 and v3.14,
// and cobra v1.10.
type framework struct {
	label string
	pkg   string
	// types are the named types whose values are commands.
	types map[string]bool
	// name is the field holding the command's name. With nameIsUse, it is
	// cobra's Use line, whose first word is the name (as cobra's Name()).
	name      string
	nameIsUse bool
	desc      string
	// handlers are the fields that hold what a command runs, in preference order.
	handlers []string
	// children are the fields that hold subcommands.
	children []string
	// ctor is a package function returning a new command, configured
	// afterwards through field assignments (v1's and v2's cli.NewApp).
	ctor string
	// adder is a method that attaches subcommands (cobra's AddCommand).
	adder string
}

var urfaveV1V2 = framework{
	types:    map[string]bool{"App": true, "Command": true},
	name:     "Name",
	desc:     "Usage",
	handlers: []string{"Action"},
	children: []string{"Commands", "Subcommands"},
	ctor:     "NewApp",
}

var frameworks = []*framework{
	with(urfaveV1V2, "urfave/cli v1", "github.com/urfave/cli"),
	with(urfaveV1V2, "urfave/cli v2", "github.com/urfave/cli/v2"),
	{
		label:    "urfave/cli v3",
		pkg:      "github.com/urfave/cli/v3",
		types:    map[string]bool{"Command": true},
		name:     "Name",
		desc:     "Usage",
		handlers: []string{"Action"},
		children: []string{"Commands"},
	},
	{
		label:     "cobra",
		pkg:       "github.com/spf13/cobra",
		types:     map[string]bool{"Command": true},
		name:      "Use",
		nameIsUse: true,
		desc:      "Short",
		handlers:  []string{"RunE", "Run"},
		adder:     "AddCommand",
	},
}

func with(f framework, label, pkg string) *framework {
	f.label, f.pkg = label, pkg
	return &f
}

func frameworkFor(pkgPath string) *framework {
	for _, f := range frameworks {
		if f.pkg == pkgPath {
			return f
		}
	}

	return nil
}

// isFrameworkPackage reports whether path is part of a CLI library itself,
// such as cobra/doc, whose commands are the library's, not the program's.
func isFrameworkPackage(path string) bool {
	for _, f := range frameworks {
		if path == f.pkg || strings.HasPrefix(path, f.pkg+"/") {
			return true
		}
	}

	return false
}
