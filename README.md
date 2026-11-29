# wayfinder

Find your way around a large Go codebase from Neovim: which commands a
program has, how a flow runs through it, and how a package works inside.

wayfinder is two small halves:

- **`wayfinder-go`**, a Go CLI that reads the code with Go's own type checker and
  prints JSON. It builds and runs nothing.
- **a Neovim plugin** that shows that JSON as a tree in a float, beside the
  code it is about, and jumps to the code. It does no analysis.

No LLM is involved, or needed. Everything shown comes from the source.

The name is not tied to Go on purpose: the viewer reads a language-neutral
tree document and the call tree comes from the language server's standard
call hierarchy, so another language needs only its own analyzer beside
`wayfinder-go`.

## Requirements

- Neovim 0.11 or newer
- Go 1.26 or newer to build `wayfinder-go`, and the `go` command on `PATH`
  when it runs (it reads modules through `go list`). Like gopls, it must be
  built with a Go at least as new as the `go` directive of the module it
  reads.
- [nui.nvim](https://github.com/MunifTanjim/nui.nvim)
- Optional: gopls running for the module (calls, callers, implementations,
  flow), telescope.nvim (search and the package picker with a preview), the
  Go treesitter grammar (objects in Go's colours), which-key.nvim (lists
  the keys of each window, with what they do), a Nerd Font (icons)

`:checkhealth wayfinder` checks all of these; `:help wayfinder` has the
commands, keys and options.

## Install

wayfinder has no keys of its own outside its windows and needs no `setup()`
call; `setup()` only changes options. The plugin and the `wayfinder-go`
binary come from the same repository: install the plugin, then build the
binary from it (each way below shows how), and rebuild it after updates;
wayfinder says so when plugin and binary do not match.

### vim.pack (Neovim 0.12)

Neovim's own package manager. The `PackChanged` hook builds the binary on
install and update; it must come before `vim.pack.add()`:

```lua
vim.api.nvim_create_autocmd("PackChanged", {
  callback = function(ev)
    local name, kind = ev.data.spec.name, ev.data.kind
    if name == "wayfinder" and (kind == "install" or kind == "update") then
      vim.system({ "go", "install", "./cmd/wayfinder-go" }, { cwd = ev.data.path }):wait()
    end
  end,
})

vim.pack.add({
  "https://github.com/MunifTanjim/nui.nvim",
  "https://github.com/shrukan/wayfinder",
})

vim.keymap.set("n", "<leader>ow", "<cmd>Wayfinder<cr>", { desc = "Explore the module" })
vim.keymap.set("n", "<leader>of", "<cmd>Wayfinder flow<cr>", { desc = "Flow from this function" })
vim.keymap.set("n", "<leader>oo", "<cmd>Wayfinder objects<cr>", { desc = "Objects sidebar" })
```

`vim.pack.update()` updates both; the hook rebuilds the binary.

### lazy.nvim

The repository has a `lazy.lua`, so the name alone brings nui.nvim and the
build step. Don't lazy-load it: its startup cost is one command definition,
everything else loads when it is used, and only a loaded plugin has its
`:checkhealth wayfinder` and `:help wayfinder`.

```lua
{ "shrukan/wayfinder" }
```

With keys and options (`lazy = false`, since `keys` would otherwise defer
loading):

```lua
{
  "shrukan/wayfinder",
  lazy = false,
  keys = {
    { "<leader>ow", "<cmd>Wayfinder<cr>", desc = "Explore the module" },
    { "<leader>of", "<cmd>Wayfinder flow<cr>", desc = "Flow from this function" },
    { "<leader>oc", "<cmd>Wayfinder cmds<cr>", desc = "Command tree" },
    { "<leader>op", "<cmd>Wayfinder pkg<cr>", desc = "Package of this file" },
    { "<leader>oP", "<cmd>Wayfinder pkgs<cr>", desc = "Find a package" },
    { "<leader>oo", "<cmd>Wayfinder objects<cr>", desc = "Objects sidebar" },
  },
  opts = {}, -- { bin = "wayfinder-go", layout = "float", expand = 0, float = {…}, split = {…} }
}
```

`:Lazy build wayfinder` rebuilds the binary by hand.

### Packages (Neovim 0.11, no plugin manager)

Neovim loads everything under `pack/*/start` of its data directory:

```sh
dir=~/.local/share/nvim/site/pack/wayfinder/start
git clone https://github.com/MunifTanjim/nui.nvim "$dir/nui.nvim"
git clone https://github.com/shrukan/wayfinder "$dir/wayfinder"
(cd "$dir/wayfinder" && go install ./cmd/wayfinder-go)
nvim -c "helptags $dir/wayfinder/doc" -c q
```

After a `git pull`, run the `go install` again.

### The binary

Every way above runs `go install ./cmd/wayfinder-go` in the plugin's
directory; the binary lands in `$(go env GOPATH)/bin`, which must be on
`PATH` (or set `bin` to its path). Without the plugin's checkout:

```sh
go install github.com/shrukan/wayfinder/cmd/wayfinder-go@latest
```

## Quick start

1. Open a Go file of a module, with gopls running.
2. `:Wayfinder` opens the module: its commands (if it has a CLI) and its
   packages, the ones the module relies on most first.
3. Move with `j`/`k`: the code of the entry under the cursor shows beside
   the tree. `<CR>` opens an entry, `<C-w>l` (or your own window key,
   such as `<C-l>`) goes into the code.
4. Open a package: its entry points, types, state and files. `gp` on any
   entry opens its package, `<C-o>` comes back.
5. On a function, `<CR>` shows what it calls, `gr` who calls it.
6. `?` lists the keys of the pane you are in; `q` closes.

## Use

`:Wayfinder` in any file of a Go module opens the module: its commands,
where a package uses urfave/cli or cobra, and its packages as a directory
tree, each with how many packages import it, how many it imports and how
many lines it has (tests left out; summed for a directory). The most relied
on come first: a package weighs one plus one per importer.
Everything opens in place and is read when first opened: a package opens
into its whole view (below), the commands into the command tree, and a
package's imports and importers open into theirs, so the import graph can
be walked. Read results are kept for the session and forgotten when a Go
file is saved, so opening something again, or going back, is instant.

Three keys move between views and along the code, in every view:

| Key | |
|---|---|
| `gp` | the package of the entry under the cursor, in its own view |
| `<C-o>` | back to the view before, the cursor where it was (without one, Vim's own jump back) |
| `gr` | who calls the function under the cursor, from gopls; each caller opens into what it calls, and `gr` on it goes up further |
| `-` | up to the entry this one belongs to |

The other views are starting points into the same tree, with the same keys:
`:Wayfinder pkg` starts at the package of the current file, `:Wayfinder
cmds` at the commands, and `:Wayfinder flow` at the function under the
cursor in the code: what it calls, and with `gr` who calls it (it needs
gopls).

`:Wayfinder cmds` in any file of a Go module opens its command tree,
collapsed (`expand = 1` would open the first level), in a float with two
panes: the tree, and beside it the code of the entry under
the cursor. Moving through the tree is the exploring; the code pane follows
at once, so nothing opens or closes while you look around. A command names
its package (`serve · servercmd`) on a root and where it moves to another
one, unless the package is named as the command is.

| Key | In the tree |
|---|---|
| `<CR>` | toggle an entry with children; on a leaf (a handler), go into the code |
| `gd` / `<C-w>l` | go into the code of any entry (also your own window key, such as `<C-l>`) |
| `go` | open the code for real in the window below, and close the float |
| `o` / `<Tab>` | toggle |
| `l` / `h` | expand / collapse, or go to the parent |
| `L` / `H` | expand everything below / collapse everything |
| `K` | show the full entry |
| `/` | find any entry by its path, description and, for a command, its package, collapsed ones too (Telescope, with the code as preview) |
| `O` | right pane: the code, the objects of the function under the cursor above the code, or the objects alone |
| `p` | hide or show the right pane |
| `D` | details: full lines, or compact ones with names and badges only |
| `q` | close |

A handler opens, like any entry, into what it calls: gopls's call
hierarchy, fetched when you first expand it, in the order the calls appear
in the body. Calls into the stdlib and other modules are counted in one line
instead of listed. An interface method (`[interface]`) opens into its
implementations, and every call opens further the same way. Without gopls
running for the module, `<CR>` on a handler goes into its code instead. `L`
expands only what is loaded, so it never sets off a cascade of requests.

Every function shows the types it takes and returns after its name,
`put(context.Context, store.Store, io.Reader, store.Options) error`,
each type qualified by its package so a list of calls reads the same
throughout; `K` shows the full signature with the names.

The right pane shows the code and, above it, the **objects** of the
function under the cursor (for a command, of its handler): what it works
with, by kind, each with how often it is used. Both follow the cursor. `O`
cycles through code and objects, the code alone, and the objects alone, the
whole height. Where the float is under 40 lines there is no room for both:
it starts with the code, and `O` switches to the objects alone
(`float.objects = "auto" | true | false`, `float.objects_height = "35%"`,
`float.stack_lines = 40`). `<C-w>l` goes into the code, and from there
`<C-w>k` up into the objects, `<C-w>j` back down (or your own window keys). In the objects, `<CR>`
shows an object's definition in the code below, and the cursor stays for
the next one. `p` hides the pane so the tree gets the whole width, and on a
screen narrower than 140 columns it starts hidden (`float.preview` sets it:
`"auto"`, `true` or `false`). Lines start compact, names and badges only,
where the tree is narrower than 70 columns (`details = "auto" | "full" |
"compact"`); `D` switches, and `K` shows everything about an entry either
way.

| Group | Lists |
|---|---|
| parameters, results | with the receiver; `unused` where a parameter is never read |
| locals | every variable, constant and type the body declares |
| fields | the module's struct fields it reads or writes (`cfg.Addr`, or set in `store.Options{Sync: …}`), with `read ×n` / `write ×n` |
| types | the module's types it names, with their kind (struct, interface, …) |
| package vars | package-level variables and constants it reads |
| func values | functions it passes or stores instead of calling: what the call tree cannot follow |

Every key can be changed or turned off, by window and action; the help and
the border hints follow, and each key has a description, so which-key
lists them:

```lua
opts = {
  keys = {
    tree = { close = { "q", "<Esc>" }, search = false, help = "<F1>" },
    sidebar = { close = "Q" },
  },
}
```

Moving between the panes of the float uses the keys that move between
windows, written `"<wincmd-l>"` (h, j, k): Vim's `<C-w>l` and your own
mappings that run a window move, such as `<C-l>` mapped to `<C-w><C-l>`. A
mapping to a Lua function (smart-splits, tmux navigators) cannot be read;
add its key by name.

The actions and their defaults are in `require("wayfinder.keys").defaults`
and `:help wayfinder-config-keys`.

`(n)` after a group is its number of entries. `used ×n` counts how often a
name appears in the function, signature included; `read ×n` / `write ×n`
count a field's reads and writes; `×n` on a call in the tree counts the
places that call it.

Objects and signatures read as code: they are highlighted with the Go
treesitter grammar and your colorscheme's groups, as in the code pane (with
the viewer's own colours where the grammar is not installed). Types, fields,
package variables and functions show the first sentence of
their godoc, as functions in the tree do (for a field, its trailing comment
counts too). Calls stay in the call tree; objects from the stdlib and other modules are
counted, not listed. Signatures and objects come from `wayfinder-go func`,
which type-checks only the packages asked about (well under a second for a
few functions), once per level of calls and once per function shown.

In the code pane it is an ordinary buffer: read, search, use LSP, edit.
`q`, `<C-h>` or `<C-w>h` goes back to the tree, `go` opens the file for real where the
cursor is, `g?` lists these keys (`?` stays Vim's backward search there).
A file another Neovim has open is shown read-only (`[RO]`). Leaving the
float for another window closes it.

Below the panes, a footer shows the entry under the cursor in full, its
signature, badges and description, wrapped across the whole float: what a
narrow tree cuts off is read there (`float.footer = false` turns it off,
`float.footer_lines = 2` sets its height). The tree's bottom border shows
the command path of the entry under the cursor (`tool › db › migrate`); `?` and `K` open the keys and the full entry in a
small float.

Without a float, `layout = "current"` takes over the current window (`<CR>`
on a leaf and `gd` jump in it, `<C-o>` comes back, `p` previews beside it)
and `layout = "split"` opens a sidebar beside the current window. One
command can pick another layout: `:Wayfinder cmds current`. A module without
commands opens nothing; wayfinder says so instead.

On the command line:

```sh
wayfinder-go cmds [-C dir]   # command tree of the module containing dir
wayfinder-go func [-C dir] file:line…   # signature and objects of each function
wayfinder-go pkg [-C dir] [package]   # one package: API, fields, uses, imports
wayfinder-go pkgs [-C dir]   # package import graph, with importers
```

## Design

### Three questions

wayfinder is built around the three questions people ask of an unfamiliar
codebase. Each gets one view, and each works on any Go repository: no
project conventions, ADRs or docs are assumed.

1. **What can this program do?** → `cmds`: the CLI's command tree, each
   command with its handler function. *(done)*
2. **How does this flow work?** Down from a handler: what it calls, from
   gopls's call hierarchy, loaded as you expand, filtered to the module,
   with interface methods branching into their implementations. *(done,
   in the viewer)* Still planned: callers up to the entry points, marks for
   `go` statements and channel operations, and a whole-program call graph
   (SSA with VTA) where gopls's static view is not enough.
3. **How does this package work?** → `pkg`: its doc summary; its API as
   godoc groups it, ranked by how much the module's other packages use
   each part, with the places that use it; what each entry point calls
   inside the package; its files, state, complex functions and effects;
   its numbers; its imports and importers. *(done)* Still planned: the
   interfaces from elsewhere it implements, the tests that exercise each
   entry point, and change frequency from git.

### One shape, one viewer

Every view prints the same document, so the Neovim side is a single tree
renderer and a new view needs no new UI:

```json
{
  "view": "cmds",
  "module": "example.com/app",
  "roots": [
    {
      "label": "serve", "kind": "command", "detail": "run the server",
      "badges": ["hidden"],
      "loc": { "file": "/abs/path/main.go", "line": 12, "col": 2 },
      "children": []
    }
  ],
  "warnings": []
}
```

`kind` picks the icon and highlight. The CLI prints `command`, `handler`,
`unresolved` and `cycle`; the viewer adds `call`, `impl` and `outside` as it
loads calls from gopls.

### What is analyzed, and how cheaply

- **`cmds` and `pkg` need type information only.** wayfinder type-checks
  from source just the packages that matter to the view and takes
  everything else from the compiler's export data. That is fast even on a
  large module.
- **`flow` needs a whole-program call graph** (SSA with VTA from
  `golang.org/x/tools`, which follows interface dispatch far better than
  CHA). That is the expensive part, so it will need measuring and a disk
  cache keyed by file hashes.

### `cmds` in detail

Supported libraries, from their public types:

| Library | Command types | Name | Description | Handler | Subcommands |
|---|---|---|---|---|---|
| urfave/cli v1 | `App`, `Command`; `cli.NewApp()` | `Name` | `Usage` | `Action` | `Commands`, `Subcommands` |
| urfave/cli v2 | `App`, `*Command`; `cli.NewApp()` | `Name` | `Usage` | `Action` | `Commands`, `Subcommands` |
| urfave/cli v3 | `*Command` | `Name` | `Usage` | `Action` | `Commands` |
| cobra | `*Command` | first word of `Use` | `Short` | `RunE`, else `Run` | `AddCommand(…)` |

`Aliases`, `Hidden` and `Deprecated` are shown too.

Commands are values, so finding the tree means following values. A command
comes into being at a *site*: a composite literal of a command type, or a
constructor call such as `cli.NewApp()`. From a site, wayfinder follows the
value:

- through variables (local and package-level) and function results
- through parameters, from the arguments at every call site
- through `append`, slice literals and spread arguments
- into commands that dependency modules build and the program mounts

It attaches what field assignments (`app.Commands = …`, `c.Run = …`) and
`AddCommand` calls add to it. Names that are not literals are worked out
where the source fixes them: constants, constant indexes into literal
slices, concatenations, and string parameters. One literal built per call
with different names shows as a set, `{a, b}`.

The handler entry points at the function to read. When a function literal
only calls the real handler, it points at that handler.

The analysis does not depend on order: a value assigned anywhere counts
everywhere, which matches how CLIs are wired. Only packages that import a
CLI library are type-checked from source, including such packages in
dependency modules. Roots are the commands no other command holds, created
in the module itself, largest first.

**Limits:**
- Commands that come from somewhere the source cannot show, such as an
  interface method or a map filled at run time, are listed as `unresolved`
  instead of being dropped.
- Values defined in a package that imports no CLI library are not seen: such
  a package comes from export data, which has no initializers.
- Flags a helper builds in a loop over a list (one literal per value type,
  the count decided at run time) show as one entry per literal, named by
  the expression that computes the name.

### The objects sidebar

`:Wayfinder objects` (`<leader>oo` in the example keys) toggles a window on
the right, beside the code you edit, with the objects of the Go function
the cursor is in, the same list as the viewer's objects pane. It follows the
cursor a moment after it stops; between functions the last one stays.
`<CR>` on an object opens its definition in the window you edit in, `<CR>`
or `o` on a group folds it, `q` closes. The CLI reads files from disk, so
after `:w` the sidebar reads anew, and until then it says the file has
unsaved changes (`sidebar.width = 50` sets its width).

### `pkg` in detail

`:Wayfinder pkg` opens the package of the current file (`<leader>op` in the
example keys), `:Wayfinder pkg internal/store` another one, by its path in
the module, its import path or its directory. `:Wayfinder pkgs`
(`<leader>oP`) finds one by name, path or doc in a picker (Telescope, or
`vim.ui.select`), the most imported first, and opens it. It opens with its groups:

| Group | Holds |
|---|---|
| entry points | the exported functions and methods, the most used first. Each opens into the places of the module that use it (`used in`, one line per function, as code) and what it calls inside the package, nested: the mechanism. A function is laid out once per tree; where it comes again it says `↑ above` |
| types | each exported type, opening into where it is used and what godoc puts under it: for a struct every field, unexported ones too, with type, tag and comment; for an interface its implementations (from gopls, when opened) and methods; typed constants and variables; constructors; methods |
| vars, consts | the rest of the API, with their value (`= 64`, `= errors.New(…)`) |
| state | package-level variables its functions write, with who writes them, and its `init` functions: state that lives between calls |
| files | each file with its doc and its types and functions in source order; in Go a file is often one mechanism |
| imports, imported by | the module's packages on either side, with their doc's first sentence |

Every part carries `used ×n in m pkgs`: how often the module's other
packages name it. A type counts with its constructors, methods and fields,
so a type reached only through `NewDisk` still ranks high. Uses through an
interface count for the interface's method, not for the implementations.

Functions carry two marks where they apply:

- `complex n`: cognitive complexity of 15 or more, counted as gocognit
  does (nesting costs more than length). Where to read slowly.
- `effects: …`: what it does beyond computing, through the standard
  library: `fs`, `env`, `net`, `db`, `exec`, `os`, `time`, `rand`, `log`,
  `stdio`, and concurrency: `go`, `chan`, `sync`. Pure logic has none.

The package's own line holds its numbers: files and lines, imported by
(how central it is), imports (how much it builds on), instability
(imports ÷ (imports + importers): near 0 a foundation, near 1 a consumer),
how much of it is API, how much of that the module does not use, and how
many functions are complex. They count structure, not quality.

Functions work as in `cmds`: the objects pane shows their objects, and a
leaf of the call tree opens further through gopls. Only the package and its
importers are type-checked from source (about two seconds for a large
package with a dozen importers).

### Tests

With [Task](https://taskfile.dev):

```sh
task test        # Go tests, then the viewer's tests in a headless Neovim
task lint        # gofmt, golangci-lint, stylua
task fmt
```

The viewer's tests clone nui.nvim into `.tests/` (or use `NUI=<checkout>`),
use gopls when it is installed, and the Go treesitter grammar when `GO_TS`
names where it is (`GO_TS=~/.local/share/nvim/site`); `NVIM=<path>` tests
another Neovim. CI runs them on the oldest supported Neovim and the newest.

`internal/cmds/testdata` holds programs written against the real libraries
in the styles their docs show, plus a library module whose commands a
program mounts.

## Contributing

Code leaves a blank line after a block (a closing `}` or `end`) before the
next statement; golangci-lint checks it in Go (`wsl_v5`'s `after-block`),
and `task fmt` adds the missing ones.

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org)
(`feat:`, `fix:`, `docs:`, …), which CI checks. release-please builds the
changelog and the next version from them: it keeps a release pull request
open, and merging it tags the release.

## License

MIT, see [LICENSE](LICENSE).
