# wayfinder

A Neovim plugin for exploring Go code: packages, entry points, call flows
and the impact of a change, as one tree with the source beside it.

![The calls and callers of a function, with the objects and the code of the caller under the cursor](docs/images/flow.png)

## Features

- **Module overview**: packages as a directory tree, the most relied on
  first, and the commands of a urfave/cli or cobra program.
- **Entry points**: what a package offers, ordered by how much the module
  uses it, each with the places that use it and what it calls inside.
- **Call flow**: what a function calls and who calls it, opened step by
  step.
- **Impact**: the old and new code of a branch's changes, the functions,
  commands and tests that reach them, and what no test reaches. One key runs
  just those tests.
- **References, peek and hover**: from the language server, with what
  wayfinder knows of each function, such as its complexity and effects.
- **Command line**: the tests a change needs as JSON, for scripts and coding
  agents.

wayfinder reads the source with Go's own type checker. References, peek,
hover and call flow also work with other language servers.

## Requirements

- Neovim 0.11 or newer
- [nui.nvim](https://github.com/MunifTanjim/nui.nvim)
- For the Go views (the module, `pkg`, `cmds`, `impact`, `objects`): Go 1.26
  or newer, to build `wayfinder-go`; the `go` command must be on `PATH` when
  it runs. Like gopls, it must be built with a Go at least as new as the `go`
  directive of the module it reads.

Without Go, `peek`, `hover`, `refs` and `flow` still work: they need only a
language server.

Optional, each adding something:

| Plugin or tool | Adds |
|---|---|
| gopls, running for the module | calls, callers, implementations, `:Wayfinder flow` for Go |
| any other language server | peek, hover and refs; flow where it has a call hierarchy |
| telescope.nvim | search and the package picker with a preview |
| the Go treesitter grammar | objects and signatures in your colorscheme's Go colours |
| which-key.nvim | the keys of each window, with what they do |
| a Nerd Font | the icons |

`:checkhealth wayfinder` checks all of these.

## Installation

The plugin and its binary, `wayfinder-go`, come from the same repository:
install the plugin, then build the binary in its directory with `go install
./cmd/wayfinder-go`, again after each update. Each way below does that for
you, and without Go the build can be left out. wayfinder says so when plugin
and binary do not match. No `setup()` call is needed; it only changes
options.

**lazy.nvim.** The repository's `lazy.lua` brings nui.nvim and the build
step, so the name is enough:

```lua
{
  "shrukan/wayfinder",
  lazy = false, -- it costs one command at startup; help and checkhealth need it loaded
  keys = {
    { "<leader>ow", "<cmd>Wayfinder<cr>", desc = "Explore the module" },
    { "<leader>of", "<cmd>Wayfinder flow<cr>", desc = "Flow from this function" },
    { "<leader>oo", "<cmd>Wayfinder objects<cr>", desc = "Objects sidebar" },
    { "<leader>oi", "<cmd>Wayfinder impact<cr>", desc = "Impact of this branch" },
    { "<leader>cd", "<cmd>Wayfinder peek<cr>", desc = "Peek definition" },
    { "<leader>ce", "<cmd>Wayfinder hover<cr>", desc = "Hover" },
  },
  opts = {},
}
```

**vim.pack (Neovim 0.12).** The hook builds the binary on install and
update, so it comes before `vim.pack.add()`:

```lua
vim.api.nvim_create_autocmd("PackChanged", {
  callback = function(ev)
    local name, kind = ev.data.spec.name, ev.data.kind
    local changed = name == "wayfinder" and (kind == "install" or kind == "update")
    if changed and vim.fn.executable("go") == 1 then
      vim.system({ "go", "install", "./cmd/wayfinder-go" }, { cwd = ev.data.path }):wait()
    end
  end,
})
vim.pack.add({
  "https://github.com/MunifTanjim/nui.nvim",
  "https://github.com/shrukan/wayfinder",
})
vim.keymap.set("n", "<leader>ow", "<cmd>Wayfinder<cr>", { desc = "Explore the module" })
```

**Packages, without a plugin manager:**

```sh
dir=~/.local/share/nvim/site/pack/wayfinder/start
git clone https://github.com/MunifTanjim/nui.nvim "$dir/nui.nvim"
git clone https://github.com/shrukan/wayfinder "$dir/wayfinder"
(cd "$dir/wayfinder" && go install ./cmd/wayfinder-go)
nvim -c "helptags $dir/wayfinder/doc" -c q
```

The binary lands in `$(go env GOPATH)/bin`, which must be on `PATH` (or set
`bin` to its path). Without the plugin's checkout:
`go install github.com/shrukan/wayfinder/cmd/wayfinder-go@latest`.

## Usage

1. Open a Go file of a module, with gopls running.
2. `:Wayfinder` opens the module: its commands, if it has a CLI, and its
   packages, the ones the module relies on most first.
3. Move with `j`/`k`; the code of the entry under the cursor shows on the
   right, the entry in full in the footer below. `<CR>` opens an entry.
4. Open a package: its entry points, types, state and files. `gp` on any
   entry opens its package, `<C-o>` comes back.
5. On a function, `<CR>` shows what it calls, `gr` who calls it.
6. `?` lists the keys of the pane you are in; `q` closes.

### Commands

| Command | Opens |
|---|---|
| `:Wayfinder` | the module: its commands and its packages |
| `:Wayfinder pkg [package]` | a package, by default the current file's |
| `:Wayfinder pkgs` | a picker to find a package by name, path or doc |
| `:Wayfinder cmds` | the command tree |
| `:Wayfinder flow [callers]` | the function under the cursor: what it calls, and with `gr` (or `callers`, at once) who calls it; any language whose server has a call hierarchy |
| `:Wayfinder objects` | toggles the objects sidebar beside the code |
| `:Wayfinder peek [type]` | the definition under the cursor (or its type's) in a float, from any language server |
| `:Wayfinder impact [ref]` | what this branch's changes touch: changed functions, who reaches them, the commands and tests that do, what no test reaches |
| `:Wayfinder refs [part]` | where the symbol is defined, used and implemented, as a tree, from any language server |
| `:Wayfinder hover` | what the language server says about the symbol, laid out, with wayfinder's facts for Go |

All views share one tree and the same keys. What was read is kept until a Go
file is saved, so opening it again is instant. A view can name its layout:
`:Wayfinder cmds split`. `:help wayfinder` describes everything in full.

## Views

### Module

![The module: its packages, one of them open](docs/images/module.png)

`:Wayfinder` lists the packages by how many others import them, each with its
importers, imports and size. A package opens in place; its imports and
importers open into theirs, so the import graph can be walked.

### Package and entry points

![The entry points of a package: one is open, with the place that uses it, shown in the code, and what it calls inside the package](docs/images/entry-points.png)

`:Wayfinder pkg` shows how a package is used and how it works. Its **entry
points** are the exported functions and methods, the most used first. Each
opens into the places of the module that use it, as code, and into what it
calls inside the package.

The other groups:

| Group | Holds |
|---|---|
| types | each exported type: where it is used, a struct's fields (unexported too, with tags and comments), an interface's implementations and methods, its constructors, methods and typed constants |
| vars, consts | the rest of the API, with values |
| state | package-level variables its functions write, with who writes them, and `init` functions |
| files | each file with its doc and its declarations; in Go a file is often one mechanism |
| imports, imported by | the module's packages on either side |

### Impact

![The impact of a change: the old line above the new one, the three tests that reach it, failed, and two new functions without a test](docs/images/impact.png)

`:Wayfinder impact` shows what a branch changes since it left the default
branch, uncommitted changes included. `:Wayfinder impact v0.1.0` compares
with any ref.

- **Code**: new lines are marked in the file, the old ones stand above them
  (`d` hides them). A deleted function shows as it was.
- **Reach**: the functions, commands and tests that reach a change, with the
  way down (`app run via run → Load → ModuleRoot`). `→` is a call; `⇢` is
  what may reach it: a call through an interface, a function passed on, or a
  use of a type, variable or constant.
- **Tests**: `t` runs the tests that reach the changes and lists the
  failures at the line that failed.
- **Untested**: the changed functions no test reaches, exported ones as a
  warning, unexported ones, getters and setters as info.
- **Other files**: everything else that changed, Markdown included, with its
  old and new lines. A file built in with `//go:embed` leads to the tests
  that reach its variable, one in `testdata/` to the tests of its package. A
  change of `go.mod` or `go.sum` asks for the full suite.

### References

![The references of a method, each under the function it is in](docs/images/refs.png)

`:Wayfinder refs` shows the definition, references and implementations of
the symbol under the cursor. The uses gather by package, each under the
function it is in, which opens into what it calls. Other languages get their
files and the lines in each. `:Wayfinder refs implementations` shows one part
alone.

### Commands of a program

`:Wayfinder cmds` reads urfave/cli (v1–v3) and cobra programs: commands with
their subcommands, handler and flags. A handler opens into what it calls,
and an interface method into its implementations.

### Peek and hover

`:Wayfinder peek` shows a definition in a float below the cursor. It is the
file's own buffer, so it can be edited there. Peek again inside it to go
deeper; `q` goes back, `go` opens the file, and `<C-v>` `<C-x>` `<C-t>` open
it in a split or tab.

`:Wayfinder hover` lays out the language server's hover: the declaration as
highlighted code, then the doc, with its link on `gx`. For Go it adds what
wayfinder knows: `used ×3 in 2 pkgs`, `complex 18`, `effects: fs`.

### Objects

The right pane shows the code of the entry under the cursor and, in a tall
float, the objects of its function above it: parameters, results, locals,
fields with their reads and writes, types and package variables. `O`
switches between them, `p` hides the pane. `:Wayfinder objects` shows the
same list in a sidebar while you edit.

### Badges

<details>
<summary>The tags in brackets after an entry</summary>

Those that count uses (`used ×…`,
`read`/`write ×…`, `not used outside`) show in the footer only; the others
also on the tree's lines.

**Packages and directories**

| Badge | Means |
|---|---|
| `imported by 14` | how many packages of the module import it: how central it is |
| `imports 15` | how many it imports: how much it builds on |
| `25k lines`, `46 files` | its size, tests left out |
| `449 packages` | packages below a directory |
| `1 package below` | packages below a package's directory, listed after its view |
| `instability 0.52` | imports ÷ (imports + importers): near 0 a foundation, near 1 a consumer |
| `API 270 of 777` | exported declarations of all declarations |
| `153 unused outside` | exported things no other package uses |
| `107 complex` | functions of cognitive complexity 15 or more |

**Functions, types and values**

| Badge | Means |
|---|---|
| `used ×12 in 3 pkgs` | how often other packages of the module name it, and how many |
| `not used outside` | exported, but no other package uses it |
| `complex 20` | cognitive complexity of 15 or more, as gocognit counts it: read it slowly |
| `effects: fs, go` | what it does beyond computing: `fs` `env` `net` `db` `exec` `os` `time` `rand` `log` `stdio`, and `go` `chan` `sync` |
| `constructor` | returns the type it is listed under |
| `embedded`, `` `json:"dir"` `` | a struct field embedded without a name; a field's tag |
| `= 64` | a constant's value, or what a variable starts with |
| `written in init, Disk.Put` | the functions that write a package variable |
| `runs at start` | an `init` function |
| `↑ above` | laid out higher up in the same call tree |
| `×2` | a call made from 2 places |
| `interface` | called through an interface: opens into its implementations |
| `generated` | a file marked `Code generated … DO NOT EDIT` |

**Commands and flags**

| Badge | Means |
|---|---|
| `urfave/cli v3`, `cobra` | the library a root command is built with |
| `string`, `int` | a flag's type |
| `="localhost:9000"` | a flag's default |
| `$TOOL_TOKEN` | an environment variable the flag reads |
| `file:/etc/tool/retries` | a file the flag reads |
| `required`, `persistent` | a flag that must be given; a cobra flag subcommands inherit |
| `hidden`, `deprecated` | marked so in the code |

**Objects of a function**

| Badge | Means |
|---|---|
| `used ×4` | how often the name appears in the function, signature included |
| `unused` | a parameter never read |
| `read ×1`, `write ×1` | a field's reads and writes |
| `receiver` | the method's receiver |
| `via cfg` | a type met only through a variable |

</details>

## Keys

In the tree:

| Key | |
|---|---|
| `<CR>` | open or close; on a leaf, go into its code |
| `gd` | go into the code of the entry |
| `go` | open the code for real and close |
| `o` `<Tab>` | open or close |
| `l` `h` | open, close or up to the parent |
| `L` `H` | open everything loaded below, close all |
| `-` | up to the entry this one belongs to |
| `gp` | the package of the entry, in its own view |
| `<C-o>` | back to the view before |
| `gr` | who calls the function (gopls) |
| `t` | in the impact view: run the tests the changes reach |
| `d` | in the impact view: show or hide what changed in the code |
| `K` | the full entry |
| `/` | find any loaded entry: command names first, then functions and packages, descriptions, flags and env vars |
| `O` | right pane: code, objects above the code, objects |
| `p` | hide or show the right pane (outside a float: preview) |
| `D` | full or compact lines |
| `?` `g?` | the keys |
| `q` | close |

Between the panes of the float you move with the keys that move between
windows: Vim's `<C-w>h`/`j`/`k`/`l`, and your own mappings that do it (say
`<C-h>` mapped to `<C-w><C-h>`), which wayfinder picks up. In the code pane,
an ordinary buffer, `q` goes back to the tree and `g?` lists its keys; in
the objects, `<CR>` shows an object's definition.

Every key can be changed or turned off, by window and action; the help and
the hints in the borders follow:

```lua
opts = {
  keys = {
    tree = { close = { "q", "<Esc>" }, search = false, help = "<F1>" },
    sidebar = { close = "Q" },
  },
}
```

`:help wayfinder-config-keys` lists the actions; a mapping to a Lua function
(smart-splits, tmux navigators) cannot be read, so add its key there by
name, or as `"<wincmd-l>"` for the keys that move right.

## Configuration

`setup()` or lazy.nvim's `opts`; everything is optional:

```lua
{
  bin = "wayfinder-go",  -- the binary, by name or path
  layout = "float",      -- or "current" (takes over the window), "split" (a sidebar)
  details = "auto",      -- tree lines: "full", "compact", or "auto" by width
  expand = 0,            -- levels open at first
  float = {
    size = { width = "90%", height = "85%" },
    preview = "auto",    -- the right pane; "auto" hides it below 140 columns
    objects = "auto",    -- objects above the code, in a float of 40 lines or more
    footer = true,       -- the entry under the cursor in full, below the panes
  },
  sidebar = { width = 50 },
  peek = { height = 20 }, -- the peek's float, at most
  hover = { max_width = 80, max_height = 20 },
  keys = {},             -- see Keys
}
```

`:help wayfinder-config` has every option.

## Scripts and coding agents

`wayfinder-go` works without Neovim, so a script or an LLM agent can ask it
which tests a change needs:

```sh
wayfinder-go tests              # since the default branch, uncommitted changes included
wayfinder-go tests --run main   # since a ref, and run them
```

It prints JSON: what changed (`files` for what is not Go code), the tests
that reach it and how, `full_suite` when picked tests are not enough,
the changed functions no test reaches, and the `go test` command; with
`--run` also how each test went and what the failures said, exiting with 1
when one failed. For an agent, a few lines in the project's `AGENTS.md` do:

```md
After changing Go code, run `wayfinder-go tests --run` and fix what fails.
Consider a test for each function under `untested` with level `warning`;
level `info` is worth a look. Do what `full_suite` says. It can miss tests, so
run `go test ./...` before you finish.
```

## How it works

wayfinder is two halves. **`wayfinder-go`** reads a module with
`golang.org/x/tools/go/packages` and Go's type checker and prints a tree as
JSON; it builds and runs nothing. It type-checks from source only what a
view needs, a package and its importers for instance, and takes the rest
from the compiler's export data, so a large module stays fast. **The plugin**
shows that tree and asks gopls for what only a language server knows: calls,
callers and implementations. Every view prints the same document, so a new
view needs no new UI, and full support for another language would need only
its own analyzer.

<details>
<summary>How the command tree is read, and limits</summary>

The command tree follows command values from where they are created,
through variables, function results, parameters, slices and `append`, into
commands that dependency modules build:

| Library | Commands | Name | Description | Handler | Subcommands |
|---|---|---|---|---|---|
| urfave/cli v1, v2 | `App`, `Command`, `cli.NewApp()` | `Name` | `Usage` | `Action` | `Commands`, `Subcommands` |
| urfave/cli v3 | `*Command` | `Name` | `Usage` | `Action` | `Commands` |
| cobra | `*Command` | first word of `Use` | `Short` | `RunE`, else `Run` | `AddCommand(…)` |

Limits:

- A name computed at run time shows as the code that computes it
  (`version.Name()`).
- Commands that come from where the source cannot show, an interface method
  or a map filled at run time, are listed as `unresolved`.
- Values defined in a package that imports no CLI library are not seen;
  export data has no initializers.
- Calls through an interface show as the interface's method; its
  implementations open below it.
- Linux and macOS.

</details>

## Contributing

```sh
task test   # Go tests, then the viewer's tests in a headless Neovim
task lint   # gofmt, golangci-lint, stylua
task fmt
```

The viewer's tests clone nui.nvim into `.tests/` and use gopls when it is
installed; `GO_TS=<dir>` adds the Go treesitter grammar, `NVIM=<path>` tests
another Neovim. CI runs them on the oldest supported Neovim and the newest.

Code leaves a blank line after a block (a closing `}` or `end`); golangci-lint
checks it in Go and `task fmt` adds it. Commit messages follow
[Conventional Commits](https://www.conventionalcommits.org), which CI
checks; release-please turns them into the changelog and the next release.

## License

MIT, see [LICENSE](LICENSE).
