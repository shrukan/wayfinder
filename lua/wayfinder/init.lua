-- wayfinder: views of how a Go codebase is wired, from the wayfinder CLI.
-- The CLI does the analysis and prints JSON; this side only shows it.
local M = {}

M.config = {
	-- the wayfinder-go binary (go install github.com/shrukan/wayfinder/cmd/wayfinder-go@latest)
	bin = "wayfinder-go",
	-- where a view opens, unless the command names one:
	--   "float"    a centred float: the tree, and the code of the entry under
	--              the cursor beside it; closed when you leave it
	--   "current"  takes over the current window (<C-o> after a jump comes back)
	--   "split"    a sidebar beside the current window
	layout = "float",
	-- the tree's lines: "full" (signatures, descriptions), "compact" (names
	-- and badges), or "auto": compact when the tree is narrower than
	-- details_width columns; D switches either way
	details = "auto",
	details_width = 70,
	-- how many levels of the tree are open when it opens; 0 = all collapsed
	expand = 0,
	-- preview: the right pane at first; "auto" hides it below auto_width
	-- columns (p shows and hides it either way). objects: the function's
	-- objects above the code; "auto" where the float has stack_lines lines
	-- (O cycles code and objects, code, objects either way)
	float = {
		size = { width = "90%", height = "85%" },
		tree_width = "45%",
		preview = "auto",
		auto_width = 140,
		objects = "auto",
		objects_height = "35%",
		stack_lines = 40,
		-- the entry under the cursor in full, below the panes
		footer = true,
		footer_lines = 2,
	},
	split = { position = "left", size = 60 },
	-- :Wayfinder objects: the objects of the function at the cursor, in a
	-- window on the right
	sidebar = { width = 50 },
	-- :Wayfinder peek: the definition under the cursor in a float below it,
	-- at most this many lines high
	peek = { height = 20 },
	-- :Wayfinder hover: what the language server says about the symbol under
	-- the cursor, and for Go what wayfinder knows; the float at most this big
	hover = { max_width = 80, max_height = 20 },
	-- the keys of wayfinder's windows, by window and action: a key, a list
	-- of keys, or false for none; see require("wayfinder.keys").defaults
	keys = require("wayfinder.keys").defaults,
}

-- views whose JSON is a wayfinder tree document, the objects sidebar, and
-- the peek, the hover and the references, which need a language server
M.views = { "module", "cmds", "pkg", "pkgs", "flow", "objects", "peek", "hover", "refs", "impact" }
M.peeks = { "definition", "type" }
M.layouts = { "float", "current", "split" }

function M.setup(opts)
	opts = vim.deepcopy(opts or {})
	-- keys are replaced action by action: a list of keys given for an action
	-- takes the place of its default list, it is not merged into it
	local user_keys = opts.keys
	opts.keys = nil
	M.config = vim.tbl_deep_extend("force", M.config, opts)
	M.config.keys = require("wayfinder.keys").merge(M.config.keys, user_keys)
end

local function notify(msg, level)
	vim.notify("wayfinder: " .. msg, level or vim.log.levels.INFO)
end

-- the views a history entry is taken of; going back reopens them
local history = {}

-- the module the current buffer belongs to: its root and module path, or
-- nil and why not
local function module_of()
	local root = vim.fs.root(0, "go.mod")
	if not root and vim.api.nvim_buf_get_name(0) == "" then
		root = vim.fs.root(vim.uv.cwd(), "go.mod")
	end

	if not root then
		return nil, "not inside a Go module (no go.mod above this file)"
	end

	local path
	for _, line in ipairs(vim.fn.readfile(root .. "/go.mod", "", 50)) do
		path = path or line:match("^module%s+(%S+)")
	end

	return root, path
end

M.module_of = module_of

--- The shape of the CLI's output this plugin reads; wayfinder-go version
--- must report the same.
M.protocol = 3

M.install = "go install github.com/shrukan/wayfinder/cmd/wayfinder-go@latest"

--- What the Go side (the module, pkg, cmds, impact and objects views,
--- signatures) lacks: "go", which wayfinder-go is built with and runs to read
--- a module, "bin", the binary itself, or nil when both are there. Peek,
--- hover, refs and flow do without.
---@return "go"|"bin"|nil
function M.missing()
	if vim.fn.executable("go") ~= 1 then
		return "go"
	end

	return vim.fn.executable(M.config.bin) ~= 1 and "bin" or nil
end

--- What `bin version` says: its version and protocol, or nil and why not.
function M.bin_version(bin)
	bin = bin or M.config.bin
	if vim.fn.executable(bin) ~= 1 then
		return nil,
			("%s not found; install it with `%s` (with lazy.nvim, `:Lazy build wayfinder`)"):format(bin, M.install)
	end

	local ok, res = pcall(function()
		return vim.system({ bin, "version" }, { text = true }):wait(5000)
	end)

	local out = ok and res and res.code == 0 and res.stdout or ""
	local ver, proto = out:match("wayfinder%-go (%S+) %(protocol (%d+)%)")
	if not ver then
		return nil,
			("%s is older than this plugin; reinstall it with `%s` (with lazy.nvim, `:Lazy build wayfinder`)"):format(
				bin,
				M.install
			)
	end

	return { version = ver, protocol = tonumber(proto) }
end

-- checked once per session: the binary is there and speaks this plugin's
-- protocol
local checked
local function check_bin()
	if M.missing() == "go" then
		notify(
			"this view needs Go 1.26 or newer, and go is not on PATH; peek, hover, refs and flow work without it",
			vim.log.levels.WARN
		)
		return false
	end

	if checked == M.config.bin then
		return true
	end

	local v, err = M.bin_version()
	if not v then
		notify(err, vim.log.levels.ERROR)
		return false
	end

	if v.protocol ~= M.protocol then
		local which = v.protocol < M.protocol and "older" or "newer"
		notify(
			("%s %s speaks protocol %d, this plugin %d: the binary is %s; reinstall it with `%s`, or update the plugin"):format(
				M.config.bin,
				v.version,
				v.protocol,
				M.protocol,
				which,
				M.install
			),
			vim.log.levels.ERROR
		)
		return false
	end

	checked = M.config.bin
	return true
end

-- opens a tree document in the viewer, remembering how it came about so it
-- can be reopened
local function show(doc, title, root, run, opts)
	local layout = opts.layout or M.config.layout
	local viewer = require("wayfinder.tree").open(doc, {
		title = title,
		layout = layout,
		expand = run.expand,
		details = M.config.details,
		details_width = M.config.details_width,
		root = root,
		bin = M.config.bin,
		module = doc.module,
		base = doc.base,
		source_win = vim.api.nvim_get_current_win(),
		split = M.config.split,
		float = M.config.float,
	})
	viewer.run = { view = run.view, opts = { target = run.target, layout = opts.layout } }
	if opts.on_open and not run.pending then
		opts.on_open(viewer)
	end

	return viewer
end

-- :Wayfinder flow [callers]: what the function under the cursor calls
-- and, with gr (or callers, at once), who calls it, from the language
-- server's call hierarchy (gopls for Go)
local function flow(opts)
	local buf = vim.api.nvim_get_current_buf()
	local file = vim.api.nvim_buf_get_name(buf)
	local lang = require("wayfinder.lang").of(file)
	-- the project: the language's (Go: the module), else the repository,
	-- else where the server works
	local root = lang.root(file) or vim.fs.root(buf, ".git")
	local client = require("wayfinder.calls").client(root or vim.fs.dirname(file), file)
	if not client then
		return notify(
			"flow needs a language server with a call hierarchy for this file (for Go: gopls)",
			vim.log.levels.WARN
		)
	end

	root = root or client.root_dir or vim.fs.dirname(file)

	-- the signatures of Go's functions come from wayfinder-go; without it
	-- the calls are shown by name, but one that does not match is an error
	if lang.analyzed and not M.missing() and not check_bin() then
		return
	end

	local mod_root, mod_path = module_of()
	local module = mod_root and mod_path or nil
	local function open(fn)
		local doc = {
			view = "flow",
			module = module,
			roots = { { label = fn.name, kind = "func", loc = { file = fn.file, line = fn.line, col = fn.col } } },
		}
		local user_open = opts.on_open
		local o = vim.tbl_extend("force", opts, {
			on_open = function(v)
				-- its calls right away: that is what flow is asked for; with
				-- callers, who calls it as well
				local first = v.tree:get_nodes()[1]
				if first then
					v.load(first, function()
						if opts.target == "callers" then
							v.callers()
						end

						if user_open then
							vim.schedule(function()
								user_open(v)
							end)
						end
					end)
				elseif user_open then
					user_open(v)
				end
			end,
		})
		show(doc, "flow " .. fn.name, root, { view = "flow", expand = 0 }, o)
	end

	-- the function the cursor is in: Go's from its layout, without asking
	-- gopls; the rest from the server's document symbols
	if lang.name == "go" then
		local cursor = vim.api.nvim_win_get_cursor(0)
		local line, name = require("wayfinder.sidebar").enclosing(buf, cursor[1] - 1, cursor[2])
		if not line or not name then
			return notify("the cursor is not in a function", vim.log.levels.WARN)
		end

		local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ""
		return open({ name = name, file = file, line = line, col = text:find(name, 1, true) or 1 })
	end

	require("wayfinder.lsp").enclosing_function(buf, 0, function(fn, err)
		if not fn then
			return notify(err, vim.log.levels.WARN)
		end

		open(fn)
	end)
end

-- :Wayfinder refs: where the symbol under the cursor is defined, used and
-- implemented, from any language server, in the viewer
local function refs(opts)
	local part = opts.target
	if part and part ~= "" and not vim.tbl_contains(require("wayfinder.refs").parts, part) then
		return notify(
			("unknown part %q (have: %s)"):format(part, table.concat(require("wayfinder.refs").parts, ", ")),
			vim.log.levels.ERROR
		)
	end

	local name = vim.fn.expand("<cword>")
	local file = vim.api.nvim_buf_get_name(0)
	local root = require("wayfinder.lang").of(file).root(file) or vim.uv.cwd()
	local _, module = module_of()
	require("wayfinder.refs").collect(function(doc, total)
		if not doc then
			return notify(total, vim.log.levels.WARN)
		end

		if total == 0 then
			return notify(("no %s of %s found"):format(part or "references", name))
		end

		-- groups and files open, unless there are too many lines to read
		doc.module = module
		show(doc, "refs " .. name, root, { view = "refs", expand = total <= 100 and 2 or 1 }, opts)
	end, part ~= "" and part or nil)
end

--- Runs a view for the module of the current buffer and opens its tree.
---@param view? string one of M.views; "module" (everything) by default
---@param opts? { layout?: string, target?: string, on_open?: fun(viewer: table) }
--- layout overrides config.layout; target is pkg's package (an import path
--- or directory; default: the current file's); on_open gets the opened
--- viewer (for tests)
function M.run(view, opts)
	view = view or "module"
	opts = opts or {}
	if not vim.tbl_contains(M.views, view) then
		return notify(("unknown view %q (have: %s)"):format(view, table.concat(M.views, ", ")), vim.log.levels.ERROR)
	end

	if opts.layout and not vim.tbl_contains(M.layouts, opts.layout) then
		return notify(
			("unknown layout %q (have: %s)"):format(opts.layout, table.concat(M.layouts, ", ")),
			vim.log.levels.ERROR
		)
	end

	if view == "peek" then
		return M.peek(opts.target, opts)
	end

	if view == "hover" then
		return M.hover(opts)
	end

	-- any language with a call hierarchy
	if view == "flow" then
		return flow(opts)
	end

	if view == "refs" then
		require("wayfinder.tree") -- its highlight groups
		return refs(opts)
	end

	if not check_bin() then
		return
	end

	if view == "objects" then
		return require("wayfinder.sidebar").toggle(M.config.sidebar)
	end

	if view == "pkgs" then
		return M.pick_package(opts)
	end

	local root, module = module_of()
	if not root then
		return notify(module, vim.log.levels.WARN)
	end

	local args = { view }
	local expand = M.config.expand
	local target = opts.target
	if view == "pkg" then
		-- the package of the current file, unless one is named
		if not target or target == "" then
			local file = vim.api.nvim_buf_get_name(0)
			target = file ~= "" and vim.fn.fnamemodify(file, ":p:h") or root
		end

		args[2] = target
		-- one package: its groups are where to start
		expand = math.max(expand or 0, 1)
	elseif view == "impact" then
		-- a ref to compare with, else where the branch left the default one
		args[2] = target ~= "" and target or nil
		-- the groups and their packages: the whole picture at once
		expand = math.max(expand or 0, 2)
	elseif view == "module" then
		-- the commands and the top of the package tree
		expand = math.max(expand or 0, 1)
	end

	-- the view opens at once, a line saying what is being read standing in
	-- for the tree until the CLI has answered
	local waiting = {
		view = view,
		module = module,
		roots = { { label = ("reading %s of %s…"):format(view, vim.fn.fnamemodify(root, ":~")), kind = "outside" } },
	}
	local viewer = show(
		waiting,
		view == "module" and (module or view) or view,
		root,
		{ view = view, target = target, expand = expand, pending = true },
		opts
	)
	require("wayfinder.cli").run(M.config.bin, args, root, function(doc, err)
		if viewer.is_closed() then
			return -- closed while it was being read
		end

		if not doc then
			viewer.close()
			return notify(err, vim.log.levels.ERROR)
		end

		for _, w in ipairs(doc.warnings or {}) do
			notify(w, vim.log.levels.WARN)
		end

		if #(doc.roots or {}) == 0 then
			viewer.close()
			return notify(("nothing to show for %s in %s"):format(view, vim.fn.fnamemodify(root, ":~")))
		end

		local title = view
		if view == "pkg" then
			title = "pkg " .. doc.roots[1].label
		elseif view == "module" then
			title = doc.module
		end

		viewer.set_doc(doc, title)
		if opts.on_open then
			opts.on_open(viewer)
		end
	end, view == "impact")
end

--- Peeks at the definition of the symbol under the cursor, in a float.
---@param kind? "definition"|"type" the symbol's definition (default) or its type's
---@param opts? { on_open?: fun(win: integer) }
function M.peek(kind, opts)
	require("wayfinder.tree") -- its highlight groups
	require("wayfinder.peek").open(kind ~= "" and kind or nil, opts)
end

--- Shows what the language server says about the symbol under the cursor,
--- and for Go what wayfinder knows of it; when shown, goes into it.
---@param opts? { on_open?: fun(win: integer) }
function M.hover(opts)
	require("wayfinder.tree") -- its highlight groups
	require("wayfinder.hover").open(opts)
end

--- Opens another view from a viewer, which closes; back() returns to it,
--- the cursor where it was.
---@param from table the viewer navigated away from
function M.navigate(view, opts, from)
	-- the viewer stays when there is nothing to go to
	if not vim.tbl_contains({ "peek", "hover", "flow", "refs" }, view) and not check_bin() then
		return
	end

	if from and from.run then
		history[#history + 1] = { view = from.run.view, opts = from.run.opts, position = from.position() }
		from.close()
	end

	M.run(view, opts)
end

--- Whether there is a view to go back to.
function M.can_back()
	return #history > 0
end

--- Reopens the view navigated away from last.
---@param from? table the viewer to leave
function M.back(from)
	local last = table.remove(history)
	if not last then
		return notify("nothing to go back to")
	end

	if from then
		from.close()
	end

	local opts = vim.tbl_extend("force", last.opts or {}, {
		on_open = function(v)
			v.restore(last.position)
		end,
	})
	M.run(last.view, opts)
end

--- Picks one of the module's packages by name, path or doc, and opens its
--- pkg view.
---@param opts? table passed on to M.run("pkg")
function M.pick_package(opts)
	opts = opts or {}
	require("wayfinder.tree") -- its highlight groups
	local dir, why = module_of()
	if not dir then
		return notify(why, vim.log.levels.WARN)
	end

	vim.system(
		{ M.config.bin, "pkgs", "-C", dir },
		{ text = true },
		vim.schedule_wrap(function(res)
			if res.code ~= 0 then
				local err = vim.trim(res.stderr or "")
				return notify(err ~= "" and err or ("exited with " .. res.code), vim.log.levels.ERROR)
			end

			local ok, graph = pcall(vim.json.decode, res.stdout, { luanil = { object = true, array = true } })
			if not ok then
				return notify("could not read the CLI's output: " .. graph, vim.log.levels.ERROR)
			end

			local entries = {}
			for _, p in ipairs(graph.packages or {}) do
				local rel = p.path
				if rel ~= graph.module then
					rel = rel:gsub("^" .. vim.pesc(graph.module) .. "/", "")
				end

				entries[#entries + 1] = {
					path = p.path,
					rel = rel,
					importers = #(p.importers or {}),
					where = ("· %s · imported by %d · imports %d"):format(
						p.name,
						#(p.importers or {}),
						#(p.imports or {})
					),
					doc = p.doc or "",
					file = p.files and p.files[1],
				}
			end

			-- the most imported first: the packages the rest is built on
			table.sort(entries, function(a, b)
				if a.importers ~= b.importers then
					return a.importers > b.importers
				end

				return a.rel < b.rel
			end)

			local function open(e)
				if e then
					M.run("pkg", vim.tbl_extend("force", opts, { target = e.path }))
				end
			end

			local has, pickers = pcall(require, "telescope.pickers")
			if not has then
				return vim.ui.select(entries, {
					prompt = "wayfinder: package",
					format_item = function(e)
						return e.rel .. " " .. e.where .. "  " .. e.doc
					end,
				}, open)
			end

			local finders = require("telescope.finders")
			local conf = require("telescope.config").values
			local actions = require("telescope.actions")
			local state = require("telescope.actions.state")
			pickers
				.new({}, {
					prompt_title = "wayfinder: package",
					finder = finders.new_table({
						results = entries,
						entry_maker = function(e)
							return {
								value = e,
								ordinal = e.rel .. " " .. e.where .. " " .. e.doc,
								display = function()
									local text = e.rel .. " " .. e.where .. "  " .. e.doc
									local a, b = #e.rel, #e.rel + 1 + #e.where
									return text,
										{
											{ { 0, a }, "WayfinderPackage" },
											{ { a, b }, "WayfinderWhere" },
											{ { b, #text }, "WayfinderDetail" },
										}
								end,
								filename = e.file,
								lnum = 1,
							}
						end,
					}),
					sorter = conf.generic_sorter({}),
					previewer = conf.file_previewer({}),
					attach_mappings = function(buf)
						actions.select_default:replace(function()
							local sel = state.get_selected_entry()
							actions.close(buf)
							open(sel and sel.value)
						end)

						return true
					end,
				})
				:find()
		end)
	)
end

return M
