-- End-to-end test of the Neovim side against the real CLI:
--
--   go build -o /tmp/wayfinder-go ./cmd/wayfinder-go
--   WAYFINDER_BIN=/tmp/wayfinder-go NUI=~/.local/share/nvim/lazy/nui.nvim \
--     nvim --headless -u NONE -l tests/viewer_test.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.opt.rtp:prepend(vim.fn.expand(assert(os.getenv("NUI"), "set NUI to a nui.nvim checkout")))
vim.cmd("runtime plugin/wayfinder.lua")

-- the Go treesitter grammar and its highlight query, where they are
-- installed (GO_TS: the directories holding parser/go.so and
-- queries/go/highlights.scm, comma-separated); without them the viewer
-- falls back to its own colours, which the tests then check instead
for _, dir in ipairs(vim.split(os.getenv("GO_TS") or "", ",", { trimempty = true })) do
	vim.opt.rtp:append(vim.fn.expand(dir))
end

local has_go = pcall(vim.treesitter.get_string_parser, "package x", "go")
	and pcall(vim.treesitter.query.get, "go", "highlights")

local failures = 0
local function check(cond, msg)
	if not cond then
		failures = failures + 1
		io.stderr:write("FAIL: " .. msg .. "\n")
	end
end

-- a screen the size of a real one: below 140 columns the right pane would
-- start hidden
vim.o.columns, vim.o.lines = 200, 50
-- moving between windows as many configs map it: the panes of the float
-- take these keys over, as they take Vim's own <C-w>h
for _, dir in ipairs({ "h", "j", "k", "l" }) do
	vim.keymap.set("n", "<C-" .. dir .. ">", "<C-w><C-" .. dir .. ">")
end

-- without a UI, Neovim 0.12's :redraw sometimes crashes on a screen this
-- size once floats have come and gone (with a UI the same test passes);
-- there is nothing to draw headless, so redraws are skipped
if #vim.api.nvim_list_uis() == 0 then
	local command, exec2 = vim.api.nvim_command, vim.api.nvim_exec2
	vim.api.nvim_command = function(cmd)
		if cmd ~= "redraw" then
			return command(cmd)
		end
	end

	vim.api.nvim__redraw = function() end
	vim.api.nvim_exec2 = function(src, o)
		return exec2((src:gsub("%f[^\n%z]redraw%f[\n%z]", "")), o or {})
	end
end

-- stops a language server and waits until it is gone: Neovim 0.11.0 hands a
-- client that is still stopping to the next vim.lsp.start of its name
local function stop(client)
	client:stop(true)
	vim.wait(5000, function()
		return vim.lsp.get_client_by_id(client.id) == nil
	end)
end

local wayfinder = require("wayfinder")
local notes = {}
vim.notify = function(msg)
	notes[#notes + 1] = msg
end

local mod = root .. "/internal/cmds/testdata/cmdsmod"

-- the line of the handler the tests jump to, read from the fixture so its
-- edits do not break them
local run_line
for i, l in ipairs(vim.fn.readfile(mod .. "/v3app/sub/sub.go")) do
	if l:find("func (r *runner) run", 1, true) then
		run_line = i
	end
end

-- runs the view from the current window and waits for it
local function open(layout, expand)
	wayfinder.setup({ bin = assert(os.getenv("WAYFINDER_BIN"), "set WAYFINDER_BIN"), expand = expand or 1 })
	local viewer
	wayfinder.run("cmds", {
		layout = layout,
		on_open = function(v)
			viewer = v
		end,
	})
	vim.wait(20000, function()
		return viewer ~= nil
	end)

	check(viewer ~= nil, (layout or "default") .. ": the view did not open")
	return viewer
end

local function line_of(buf, pattern)
	for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
		if l:find(pattern, 1, true) then
			return i
		end
	end
end

-- the highlight groups marked in a popup's buffer
local function marked_in(buf)
	local found = {}
	local ns = vim.api.nvim_get_namespaces().wayfinder_popup
	for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
		found[m[4].hl_group] = true
	end

	return found
end

local function name_in(win)
	return win and vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)) or ""
end

local function name()
	return vim.api.nvim_buf_get_name(0)
end

-- by default everything starts collapsed: one line per root
do
	vim.cmd.edit(mod .. "/v3app/main.go")
	local v = open("current", 0)
	if v then
		local lines = vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false)
		check(#lines == 5, "collapsed: only the 5 roots: " .. #lines)
		v.close()
	end
end

-- a command names its package on a root and where it moves to another one
do
	vim.cmd.edit(mod .. "/v3app/main.go")
	local v = open("current", 3)
	if v then
		local function text(pattern)
			return vim.api.nvim_buf_get_lines(v.bufnr, line_of(v.bufnr, pattern) - 1, line_of(v.bufnr, pattern), false)[1]
		end

		check(text("tool"):find("· main", 1, true), "pkg: on a root: " .. text("tool"))
		check(text(" db"):find("· sub", 1, true), "pkg: where it moves: " .. text(" db"))
		check(not text("migrate"):find("· sub", 1, true), "pkg: not again below: " .. text("migrate"))
		check(not text("beta"):find("· main", 1, true), "pkg: not where it stays: " .. text("beta"))
		check(text(" lib"):find("· libcmd", 1, true), "pkg: a command from a library: " .. text(" lib"))
		v.close()
	end
end

-- layout "current": the tree takes over the window it was opened from
do
	vim.cmd.edit(mod .. "/v3app/main.go")
	local win, file = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
	local v = open("current")
	if v then
		check(#vim.api.nvim_tabpage_list_wins(0) == 1, "current: no new window")
		check(v.winid() == win, "current: the tree is in the window it came from")
		local lines = vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false)
		check(
			lines[1]:find("tool", 1, true) and lines[1]:find("[urfave/cli v3]", 1, true),
			"first root is tool: " .. lines[1]
		)
		check(not table.concat(lines, "\n"):find("migrate", 1, true), "deeper levels start collapsed")
		local tree = require("wayfinder.tree")
		check(lines[1]:find(tree.expander.open, 1, true), "an open entry shows the open arrow: " .. lines[1])
		check(table.concat(lines, "\n"):find(tree.expander.closed, 1, true), "a closed entry shows the closed arrow")

		-- <CR> on an entry with children toggles it instead of jumping
		local count = function()
			return #vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false)
		end

		local expanded = count()
		vim.api.nvim_win_set_cursor(win, { 1, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		check(vim.api.nvim_get_current_buf() == v.bufnr, "<CR> on a command with children stays in the tree")
		check(count() < expanded, "<CR> collapses the root")
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		check(count() == expanded, "<CR> expands it again")

		-- L, then <CR> on a handler (a leaf): the code replaces the tree in this window
		vim.api.nvim_win_set_cursor(win, { 1, 0 })
		v.expand_all()
		local handler = line_of(v.bufnr, "(*runner).run")
		check(handler ~= nil, "expand all shows the nested handler")
		vim.api.nvim_win_set_cursor(win, { handler, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		check(vim.api.nvim_get_current_win() == win, "current: jump stays in the window")
		check(name():match("v3app/sub/sub.go$"), "jump opens sub.go: " .. name())
		check(vim.api.nvim_win_get_cursor(0)[1] == run_line, "jump lands on the handler's line")

		-- <C-o> brings the tree back, where it was
		vim.api.nvim_feedkeys(vim.keycode("<C-o>"), "x", false)
		check(vim.api.nvim_get_current_buf() == v.bufnr, "<C-o> returns to the tree")
		check(vim.api.nvim_win_get_cursor(0)[1] == handler, "<C-o> returns to the same entry")

		-- h on a leaf goes to its parent
		v.collapse_or_parent()
		check(vim.api.nvim_win_get_cursor(0)[1] == line_of(v.bufnr, "migrate"), "h goes to the parent")

		-- p previews beside the tree and stays in it
		vim.api.nvim_win_set_cursor(win, { handler, 0 })
		v.jump(true)
		check(#vim.api.nvim_tabpage_list_wins(0) == 2, "p opens one window beside the tree")
		check(vim.api.nvim_get_current_buf() == v.bufnr, "p stays in the tree")
		vim.cmd("only")

		-- q gives the window its file back
		vim.api.nvim_feedkeys("q", "x", false)
		check(vim.api.nvim_win_get_buf(win) == file, "q restores the buffer the view came from")
		check(not vim.api.nvim_buf_is_valid(v.bufnr), "q removes the tree")
	end
end

-- layout "split": a sidebar right beside the source window, so a file
-- explorer further left stays where it is
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	vim.cmd("topleft vnew") -- stands in for neo-tree
	local explorer = vim.api.nvim_get_current_win()
	vim.cmd("wincmd l")
	local source = vim.api.nvim_get_current_win()
	local v = open("split")
	if v then
		local col = function(w)
			return vim.api.nvim_win_get_position(w)[2]
		end

		check(#vim.api.nvim_tabpage_list_wins(0) == 3, "split: one new window")
		check(col(explorer) < col(v.winid()) and col(v.winid()) < col(source), "split: between explorer and source")
		vim.api.nvim_win_set_cursor(v.winid(), { 1, 0 })
		vim.api.nvim_feedkeys("gd", "x", false)
		check(vim.api.nvim_get_current_win() == source, "split: gd on a command goes to the source window")
		vim.api.nvim_set_current_win(v.winid())
		vim.api.nvim_feedkeys("q", "x", false)
		check(#vim.api.nvim_tabpage_list_wins(0) == 2, "split: q closes the sidebar")
	end
end

-- layout "float" (the default): the tree and a code pane that follows the
-- cursor; going into the code and back is one key each way
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	local source = vim.api.nvim_get_current_win()
	local v = open(nil)
	if v then
		local code = v.code_win()
		local code_file = function()
			return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(code))
		end

		check(vim.api.nvim_win_get_config(v.winid()).relative ~= "", "float: the tree is floating")
		check(code and vim.api.nvim_win_get_config(code).relative ~= "", "float: so is the code pane")
		check(vim.api.nvim_get_current_win() == v.winid(), "float: the tree has the focus")
		check(code_file():match("v3app/main.go$"), "float: the pane shows the first entry at once: " .. code_file())

		-- the command path of the entry under the cursor
		vim.api.nvim_win_set_cursor(v.winid(), { 1, 0 })
		v.expand_all()
		vim.api.nvim_win_set_cursor(v.winid(), { line_of(v.bufnr, "migrate"), 0 })
		check(v.path() == "tool › db › migrate", "path: " .. v.path())
		check(
			vim.api
				.nvim_buf_get_lines(v.bufnr, line_of(v.bufnr, "(*runner).run") - 1, line_of(v.bufnr, "(*runner).run"), false)[1]
				:find("→", 1, true),
			"handlers read as →"
		)

		-- moving the cursor moves the pane, to another file too
		v.expand_all()
		local handler = line_of(v.bufnr, "(*runner).run")
		vim.api.nvim_win_set_cursor(v.winid(), { handler, 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = v.bufnr })
		vim.wait(500, function()
			return code_file():match("sub.go$") ~= nil
		end)

		check(code_file():match("v3app/sub/sub.go$"), "float: the pane follows the cursor: " .. code_file())
		check(vim.api.nvim_win_get_cursor(code)[1] == run_line, "float: at the handler's line")
		check(vim.api.nvim_get_current_win() == v.winid(), "float: following does not take the focus")

		-- <CR> on a leaf goes into the code; q comes back
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		check(vim.api.nvim_get_current_win() == code, "float: <CR> on a leaf goes into the code")
		vim.api.nvim_feedkeys("g?", "x", false)
		check(
			table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("back to the tree", 1, true),
			"g? in the code shows its keys"
		)
		vim.api.nvim_feedkeys("q", "x", false)
		vim.wait(50)
		check(vim.api.nvim_get_current_win() == code, "q closes those keys, back in the code")
		vim.api.nvim_feedkeys("q", "x", false)
		check(vim.api.nvim_get_current_win() == v.winid(), "float: q in the code comes back to the tree")
		check(vim.api.nvim_win_is_valid(code), "float: still open")

		-- ? opens the keys in a float over the tree; q closes only that
		vim.api.nvim_set_current_win(v.winid())
		vim.api.nvim_feedkeys("?", "x", false)
		local help = vim.api.nvim_get_current_win()
		check(help ~= v.winid() and vim.api.nvim_win_get_config(help).relative ~= "", "?: the keys open in a float")
		check(
			table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("go into the code", 1, true),
			"?: it lists the keys"
		)
		check(marked_in(0).WayfinderKey, "?: the keys are highlighted")
		vim.wait(50)
		check(vim.api.nvim_buf_is_valid(v.bufnr), "?: the tree stays open under it")
		vim.api.nvim_feedkeys("q", "x", false)
		vim.wait(50)
		check(not vim.api.nvim_win_is_valid(help), "?: q closes the keys")
		check(vim.api.nvim_get_current_win() == v.winid(), "?: and returns to the tree")

		-- K shows the full entry the same way (for a function, once its
		-- signature has been fetched)
		vim.api.nvim_feedkeys("K", "x", false)
		vim.wait(10000, function()
			return vim.api.nvim_get_current_win() ~= v.winid()
		end)

		check(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("run", 1, true), "K: the entry in a float")
		vim.api.nvim_feedkeys("K", "x", false)
		vim.wait(50)
		check(vim.api.nvim_get_current_win() == v.winid(), "K: K again closes it")

		-- Vim's own window motions switch panes too
		vim.api.nvim_feedkeys(vim.keycode("<C-w>l"), "x", false)
		check(vim.api.nvim_get_current_win() == code, "float: <C-w>l goes into the code")
		vim.api.nvim_feedkeys(vim.keycode("<C-w>h"), "x", false)
		check(vim.api.nvim_get_current_win() == v.winid(), "float: <C-w>h comes back")
		vim.api.nvim_feedkeys(vim.keycode("<C-l>"), "x", false)
		vim.api.nvim_feedkeys(vim.keycode("<C-h>"), "x", false)
		check(vim.api.nvim_get_current_win() == v.winid(), "float: <C-h> comes back")

		-- <C-l> goes in too, and go from there opens the file for real
		vim.api.nvim_feedkeys(vim.keycode("<C-l>"), "x", false)
		check(vim.api.nvim_get_current_win() == code, "float: <C-l> goes into the code")
		local sub = vim.api.nvim_get_current_buf()
		vim.api.nvim_feedkeys("go", "x", false)
		vim.wait(50)
		check(vim.api.nvim_get_current_win() == source, "float: go lands in the window below")
		check(
			name():match("v3app/sub/sub.go$") and vim.api.nvim_win_get_cursor(0)[1] == run_line,
			"float: go opens the file there"
		)
		check(not vim.api.nvim_buf_is_valid(v.bufnr), "float: go closes the float")
		check(vim.fn.maparg("q", "n", false, true).buffer ~= 1, "float: no mapping is left on the file")
		check(vim.api.nvim_get_current_buf() == sub, "float: the same buffer the pane showed")

		-- leaving the float for another window closes it
		local w = open(nil)
		if w then
			vim.api.nvim_set_current_win(source)
			vim.wait(50)
			check(not vim.api.nvim_buf_is_valid(w.bufnr), "float: leaving it closes it")
		end
	end
end

-- a file open in another Neovim (it has a swap file) still shows in the
-- code pane, read-only, and the viewer keeps all its keys
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	-- unloaded here, so the pane has to load it while the other one holds it
	vim.cmd("silent! bwipeout! " .. vim.fn.fnameescape(mod .. "/v3app/sub/sub.go"))
	-- it quits by itself, so a test run that dies cannot leave it behind
	local other = vim.fn.jobstart({
		"nvim",
		"--headless",
		"--clean",
		"-c",
		"call timer_start(120000, {-> execute('qa!')})",
		mod .. "/v3app/sub/sub.go",
	})
	local swapdir = vim.fn.stdpath("state") .. "/swap"
	vim.wait(5000, function()
		return #vim.fn.glob(swapdir .. "/*sub.go.sw*", false, true) > 0
	end)

	local v = open(nil)
	if v then
		v.expand_all()
		vim.api.nvim_win_set_cursor(v.winid(), { line_of(v.bufnr, "(*runner).run"), 0 })
		v.preview()
		local buf = vim.api.nvim_win_get_buf(v.code_win())
		check(vim.api.nvim_buf_get_name(buf):match("sub.go$"), "swap: the file still shows")
		check(vim.bo[buf].readonly, "swap: read-only, since another Neovim has it")
		check(vim.fn.maparg("?", "n", false, true).buffer == 1, "swap: the tree keeps its keys")
		v.close()
	end

	vim.fn.jobstop(other)
	vim.cmd("silent! bwipeout! " .. vim.fn.fnameescape(mod .. "/v3app/sub/sub.go"))
end

-- a handler opens into what it calls, from gopls, and an interface method
-- into its implementations
if vim.fn.executable("gopls") == 1 then
	vim.cmd("only")
	vim.cmd.edit(mod .. "/flowapp/main.go")
	local id = vim.lsp.start({ name = "gopls", cmd = { "gopls" }, root_dir = mod })
	vim.wait(15000, function()
		local c = vim.lsp.get_client_by_id(id)
		return c and c.initialized
	end)

	local v = open(nil)
	if v then
		local buf = v.bufnr
		local function go_to(pattern)
			local l = line_of(buf, pattern)
			check(l ~= nil, "calls: no line with " .. pattern)
			if l then
				vim.api.nvim_win_set_cursor(v.winid(), { l, 0 })
			end

			return l ~= nil
		end

		local function open_here(wait_for)
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			vim.wait(30000, function()
				return line_of(buf, wait_for) ~= nil
			end)

			check(line_of(buf, wait_for) ~= nil, "calls: expanding shows " .. wait_for)
		end

		if
			go_to("󰆍 run")
			and (vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false) or true)
			and go_to("main.run")
		then
			local function text_of(pattern)
				local l = line_of(buf, pattern)
				return l and vim.api.nvim_buf_get_lines(buf, l - 1, l, false)[1] or ""
			end

			check(
				text_of("main.run"):find("main.run(context.Context, *cli.Command) error", 1, true),
				"sig: the handler's, straight from cmds: " .. text_of("main.run")
			)
			open_here("󰊕 pick")
			vim.wait(20000, function()
				return text_of("󰊕 pick"):find("pick(bool) main.Store", 1, true) ~= nil
			end)

			check(
				text_of("󰊕 pick"):find("pick(bool) main.Store", 1, true),
				"sig: a call's, a moment later: " .. text_of("󰊕 pick")
			)

			-- O: the right pane shows the objects of the function under the
			-- cursor, and follows it
			local function pane_text()
				local cw = v.code_win()
				return cw and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(cw), 0, -1, false), "\n")
					or ""
			end

			-- a float this tall shows the objects above the code from the start
			local function objects_text()
				local ow = v.objects_win()
				return ow and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(ow), 0, -1, false), "\n")
					or ""
			end

			check(v.mode == "both" and v.objects_win() ~= nil, "both: objects above the code at first")
			vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, "main.run"), 0 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
			vim.wait(20000, function()
				return objects_text():find("parameters (2)", 1, true) ~= nil
			end)

			check(objects_text():find("parameters (2)", 1, true), "both: the objects of the entry")
			check(name_in(v.code_win()):match("flowapp/main.go$"), "both: the code below: " .. name_in(v.code_win()))
			check(
				vim.api.nvim_win_get_position(v.objects_win())[1] < vim.api.nvim_win_get_position(v.code_win())[1],
				"both: the objects on top"
			)
			vim.api.nvim_feedkeys(vim.keycode("<C-l>"), "x", false)
			check(vim.api.nvim_get_current_win() == v.code_win(), "both: <C-l> goes into the code")
			vim.api.nvim_feedkeys(vim.keycode("<C-k>"), "x", false)
			check(vim.api.nvim_get_current_win() == v.objects_win(), "both: <C-k> up to the objects")
			for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
				if l:find("onSaved", 1, true) then
					vim.api.nvim_win_set_cursor(0, { i, 0 })
				end
			end

			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			check(vim.api.nvim_get_current_win() == v.objects_win(), "both: Enter keeps the cursor in the objects")
			check(
				vim.api
					.nvim_buf_get_lines(
						vim.api.nvim_win_get_buf(v.code_win()),
						vim.api.nvim_win_get_cursor(v.code_win())[1] - 1,
						vim.api.nvim_win_get_cursor(v.code_win())[1],
						false
					)[1]
					:find("func onSaved", 1, true),
				"both: Enter shows the definition in the code below"
			)
			vim.api.nvim_feedkeys(vim.keycode("<C-j>"), "x", false)
			check(vim.api.nvim_get_current_win() == v.code_win(), "both: <C-j> down to the code")
			vim.api.nvim_feedkeys("q", "x", false)
			check(vim.api.nvim_get_current_win() == v.winid(), "both: q back to the tree")

			-- O again: the objects alone, in the whole pane
			vim.api.nvim_feedkeys("O", "x", false)
			vim.wait(20000, function()
				return pane_text():find("parameters (2)", 1, true) ~= nil
			end)

			check(v.mode == "objects" and v.objects_win() == nil, "objects: O shows them alone")
			check(vim.api.nvim_get_current_win() == v.winid(), "objects: O keeps the focus in the tree")
			for _, group in ipairs({
				"parameters (2)",
				"results (1)",
				"locals (1)",
				"package vars (2)",
				"func values (1)",
			}) do
				check(pane_text():find(group, 1, true), "objects: group " .. group)
			end

			check(pane_text():find("onSaved", 1, true), "objects: groups open, a function used as a value")
			check(
				pane_text():find("Store is implemented twice;", 1, true),
				"objects: a type with its godoc's first sentence"
			)
			-- objects read as code: Go's highlight groups where the grammar is
			-- there, the viewer's own otherwise
			local groups = {}
			for _, m in ipairs(vim.api.nvim_buf_get_extmarks(v.objects_bufnr, -1, 0, -1, { details = true })) do
				groups[m[4].hl_group or ""] = true
			end

			if has_go then
				check(groups["@type.go"] and groups["@variable.parameter.go"], "objects: Go's colours")
				check(
					groups["@constant.go"] and groups["@function.go"],
					"objects: a constant and a function value as such"
				)
			else
				check(groups.WayfinderType and groups.WayfinderParam, "objects: the viewer's colours")
			end

			vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, "󰊕 pick"), 0 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
			vim.wait(20000, function()
				return pane_text():find("memory bool", 1, true) ~= nil
			end)

			check(pane_text():find("memory bool", 1, true), "objects: the pane follows the cursor")

			-- into the objects, Enter on one shows its definition there
			vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, "main.run"), 0 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
			vim.wait(2000, function()
				return pane_text():find("onSaved", 1, true) ~= nil
			end)

			vim.api.nvim_feedkeys(vim.keycode("<C-l>"), "x", false)
			check(vim.api.nvim_get_current_win() == v.code_win(), "objects: <C-l> goes into the pane")
			for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
				if l:find("onSaved", 1, true) then
					vim.api.nvim_win_set_cursor(0, { i, 0 })
				end
			end

			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			check(name():match("flowapp/main.go$"), "objects: Enter shows the definition: " .. name())
			check(vim.api.nvim_get_current_line():find("func onSaved", 1, true), "objects: at onSaved")
			check(v.mode == "code", "objects: the pane turned to code")
			vim.api.nvim_feedkeys("q", "x", false)
			check(vim.api.nvim_get_current_win() == v.winid(), "objects: q back to the tree")

			-- p hides the right pane, the tree takes the width, p shows it again
			local width = vim.api.nvim_win_get_width(v.winid())
			vim.api.nvim_feedkeys("p", "x", false)
			vim.wait(50)
			check(v.code_win() == nil, "pane: p hides it")
			check(vim.api.nvim_win_get_width(v.winid()) > width * 1.5, "pane: the tree takes the width")
			check(
				vim.api.nvim_buf_is_valid(v.bufnr) and vim.api.nvim_get_current_win() == v.winid(),
				"pane: the float stays"
			)
			vim.api.nvim_feedkeys("p", "x", false)
			vim.wait(50)
			check(v.code_win() ~= nil, "pane: p shows it again")

			-- K shows the full signature, names and all
			vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, "main.run"), 0 })
			vim.api.nvim_feedkeys("K", "x", false)
			vim.wait(5000, function()
				return vim.bo.filetype ~= "wayfinder"
			end)

			local shown = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
			check(shown:find("func run(ctx context.Context, c *cli.Command) error", 1, true), "K: the full signature")
			local marked = marked_in(0)
			check(marked.WayfinderHandler, "K: the name in its kind's colour")
			-- Go's colours where its treesitter grammar is installed, else one
			check(
				marked["@keyword.function.go"] or marked["@keyword.go"] or marked.WayfinderSig,
				"K: the signature highlighted"
			)
			vim.api.nvim_feedkeys("q", "x", false)
			vim.wait(50)
			local pick, save, outside =
				line_of(buf, "󰊕 pick"), line_of(buf, "󰊕 save"), line_of(buf, "2 calls outside the module")
			check(pick and save and pick < save, "calls: in the order of the body")
			check(outside and outside > save, "calls: the stdlib and other modules are counted, not listed")

			go_to("󰊕 save")
			open_here("󰊕 Put")
			check(
				vim.api
					.nvim_buf_get_lines(buf, line_of(buf, "󰊕 Put") - 1, line_of(buf, "󰊕 Put"), false)[1]
					:find("[interface]", 1, true),
				"calls: an interface method is marked"
			)
			go_to("󰊕 Put")
			open_here("󰆧 (*diskStore).Put")
			check(line_of(buf, "󰆧 (memStore).Put") ~= nil, "calls: both implementations")
			go_to("󰆧 (*diskStore).Put")
			open_here("󰊕 write")
			go_to("󰊕 write")
			check(
				v.path() == "flow › run → main.run → save → Put → (*diskStore).Put → write",
				"calls: path " .. v.path()
			)
		end

		v.close()
	end

	stop(vim.lsp.get_client_by_id(id))
end

-- a command's flags sit in a collapsed group: names, type, default, env
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/cobraapp/main.go")
	local v = open(nil, 1)
	if v then
		local serve = line_of(v.bufnr, "󰆍 serve")
		vim.api.nvim_win_set_cursor(v.winid(), { serve, 0 })
		v.expand()
		local group = line_of(v.bufnr, "flags (2)")
		check(group ~= nil and group > serve, "flags: a group under the command")
		check(line_of(v.bufnr, "--addr") == nil, "flags: collapsed at first")
		vim.api.nvim_win_set_cursor(v.winid(), { group, 0 })
		v.expand()
		local addr = line_of(v.bufnr, "--addr, -a")
		local text = addr and vim.api.nvim_buf_get_lines(v.bufnr, addr - 1, addr, false)[1] or ""
		check(
			text:find("[string]", 1, true) and text:find('[=":8080"]', 1, true) and text:find("[required]", 1, true),
			"flags: " .. text
		)
		vim.api.nvim_win_set_cursor(v.winid(), { addr, 0 })
		check(v.path() == "site › serve --addr", "flags: path " .. v.path())
		-- K on the command shows its long description
		vim.api.nvim_win_set_cursor(v.winid(), { serve, 0 })
		vim.api.nvim_feedkeys("K", "x", false)
		local shown = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
		check(shown:find("serve runs the site's server", 1, true), "K: the command's long description")
		vim.api.nvim_feedkeys("q", "x", false)
		v.close()
	end
end

-- / finds an entry inside collapsed ones and reveals it (here through
-- vim.ui.select, as without Telescope)
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	local v = open(nil, 0)
	if v then
		local offered
		local select = vim.ui.select
		vim.ui.select = function(items, o, cb)
			offered = items
			for _, e in ipairs(items) do
				if e.path == "tool › db › migrate" then
					return cb(e)
				end
			end

			cb(nil)
		end

		vim.api.nvim_feedkeys("/", "x", false)
		vim.wait(200)
		vim.ui.select = select
		check(offered and #offered > 10, "search: offers every entry, collapsed ones too")
		local by_pkg = false
		for _, e in ipairs(offered or {}) do
			by_pkg = by_pkg or (e.path == "tool › db" and e.where == " · sub")
		end

		check(by_pkg, "search: a command with its package")
		-- what comes first: a command by name, then functions and a package's
		-- commands, then commands by what they do, then flags
		local t = v.search_tier
		check(t("db", { kind = "command", name = "db", pkg = "sub" }) == 0, "search: a command by name first")
		check(t("sub", { kind = "command", name = "db", pkg = "sub" }) == 1, "search: then by its package")
		check(t("sub", { kind = "handler", func = true, name = "sub.run" }) == 1, "search: functions with them")
		check(
			t("sub", { kind = "command", name = "tool", pkg = "main", desc = "run a sub task" }) == 2,
			"search: then by what it does"
		)
		check(t("sub", { kind = "flag", path = "tool › db › --sub" }) == 3, "search: then flags")
		check(t("port", { kind = "flag", path = "x › --p", where = " $PORT" }) == 3, "search: a flag by its env var")
		check(t("smq", { kind = "handler", func = true, name = "sem.query" }) == 4, "search: scattered letters last")
		local line = vim.api.nvim_get_current_line()
		check(line:find("migrate", 1, true), "search: the cursor is on the chosen entry: " .. line)
		check(vim.api.nvim_buf_is_valid(v.bufnr), "search: the float stays open")
		check(
			vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(v.code_win())):match("sub.go$"),
			"search: the code pane follows"
		)
		v.close()
	end
end

-- D switches between full and compact lines; on a screen where the tree is
-- narrow they start compact
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	local v = open(nil)
	if v then
		local function first()
			return vim.api.nvim_buf_get_lines(v.bufnr, 0, 1, false)[1]
		end

		check(not v.compact() and first():find("a v3 tool", 1, true), "details: full on a wide screen: " .. first())
		vim.api.nvim_feedkeys("D", "x", false)
		check(v.compact() and not first():find("a v3 tool", 1, true), "details: D makes them compact: " .. first())
		check(first():find("[urfave/cli v3]", 1, true), "details: badges stay")
		vim.api.nvim_feedkeys("D", "x", false)
		check(first():find("a v3 tool", 1, true), "details: D brings them back")
		v.close()
	end

	vim.o.columns = 150
	vim.cmd.edit(mod .. "/v3app/main.go")
	v = open(nil)
	if v then
		check(v.compact() and v.code_win() ~= nil, "details: compact where the tree is narrow, beside the pane")
		v.close()
	end

	vim.o.columns = 200
end

-- on a narrow screen the right pane starts hidden; <C-l> brings it back
do
	vim.cmd("only")
	vim.o.columns = 100
	vim.cmd.edit(mod .. "/v3app/main.go")
	local v = open(nil)
	if v then
		check(v.code_win() == nil, "narrow: the pane starts hidden")
		vim.api.nvim_feedkeys(vim.keycode("<C-l>"), "x", false)
		check(
			v.code_win() ~= nil and vim.api.nvim_get_current_win() == v.code_win(),
			"narrow: <C-l> shows it and goes in"
		)
		v.close()
	end

	vim.o.columns = 200
end

-- on a short screen there is no room for both: the code at first, and O
-- goes straight to the objects alone
do
	vim.cmd("only")
	vim.o.lines = 30
	vim.cmd.edit(mod .. "/v3app/main.go")
	local v = open(nil)
	if v then
		check(v.mode == "code" and v.objects_win() == nil, "short: the code alone at first")
		vim.api.nvim_feedkeys("O", "x", false)
		check(v.mode == "objects" and v.objects_win() == nil, "short: O shows the objects alone")
		vim.api.nvim_feedkeys("O", "x", false)
		check(v.mode == "code", "short: O again, the code")
		v.close()
	end

	vim.o.lines = 50
end

-- a module without commands opens nothing, it only says so
do
	vim.cmd("only")
	vim.cmd.edit(root .. "/cmd/wayfinder-go/main.go")
	notes = {}
	local opened = false
	wayfinder.run("cmds", {
		on_open = function()
			opened = true
		end,
	})
	vim.wait(20000, function()
		return table.concat(notes, "\n"):find("nothing to show", 1, true) ~= nil
	end)
	vim.wait(100)

	check(not opened, "no window for a module without commands")
	check(#vim.api.nvim_tabpage_list_wins(0) == 1, "still one window")
	check(
		table.concat(notes, "\n"):find("nothing to show", 1, true),
		"says there is nothing: " .. table.concat(notes, " | ")
	)
end

-- pkg: one package's API, its groups open at first; a struct opens into
-- its fields, constructor and methods; an interface into the types that
-- implement it, from gopls
do
	vim.cmd("only")
	local pkgmod = root .. "/internal/pkgview/testdata/pkgmod"
	vim.cmd.edit(pkgmod .. "/store/store.go")
	local id
	if vim.fn.executable("gopls") == 1 then
		id = vim.lsp.start({ name = "gopls", cmd = { "gopls" }, root_dir = pkgmod })
		vim.wait(15000, function()
			local c = vim.lsp.get_client_by_id(id)
			return c and c.initialized
		end)
	end

	local function open_pkg(target)
		local viewer
		wayfinder.run("pkg", {
			target = target,
			on_open = function(v)
				viewer = v
			end,
		})
		vim.wait(20000, function()
			return viewer ~= nil
		end)

		return viewer
	end

	local v = open_pkg()
	check(v ~= nil, "pkg: the view did not open")
	if v then
		local buf = v.bufnr
		local function lines()
			return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
		end

		local function toggle(pattern)
			local l = line_of(buf, pattern)
			check(l ~= nil, "pkg: no line with " .. pattern)
			if l then
				vim.api.nvim_win_set_cursor(v.winid(), { l, 0 })
				vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			end
		end

		check(
			lines():find("store", 1, true) and lines():find("keeps values by key", 1, true),
			"pkg: the package and its doc"
		)
		for _, g in ipairs({
			"entry points (8)",
			"types (5)",
			"vars (1)",
			"consts (1)",
			"state (3)",
			"files (2)",
			"imports (1)",
			"imported by (2)",
		}) do
			check(line_of(buf, g), "pkg: group " .. g)
		end

		toggle("types (5)")
		toggle("Disk")
		check(line_of(buf, "Dir") and lines():find('`json:"dir"`', 1, true), "pkg: a field with its tag")
		check(
			line_of(buf, "puts") and lines():find("how many puts so far", 1, true),
			"pkg: an unexported field, with its comment"
		)
		check(lines():find("[constructor", 1, true), "pkg: the constructor under its type")
		check(lines():find("NewDisk(string) *store.Disk", 1, true), "pkg: with its signature")

		-- what is not a function shows itself in full in the right pane: a
		-- package its numbers and its whole doc
		local function pane_text()
			local w = v.objects_win() or v.code_win()
			return w and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n") or ""
		end

		vim.api.nvim_win_set_cursor(v.winid(), { 1, 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
		vim.wait(3000, function()
			return pane_text():find("instability", 1, true) ~= nil
		end)
		check(pane_text():find("instability", 1, true), "about: a package's numbers: " .. pane_text())
		check(pane_text():find("Pick one with Open.", 1, true), "about: its whole doc")
		check(not pane_text():find("no function here", 1, true), "about: not 'no function here'")

		-- how it works: an entry point with the places that use it, as code,
		-- and what it calls inside the package, marked where it is complex
		toggle("entry points (8)")
		toggle("Open")
		check(lines():find("used in (2)", 1, true), "pkg: where an entry point is used")
		-- how often it is used: in the footer, not on the line
		local open_line = line_of(buf, "Open(")
		local text = vim.api.nvim_buf_get_lines(buf, open_line - 1, open_line, false)[1]
		check(not text:find("used ×", 1, true), "badges: no use count on the line: " .. text)
		vim.api.nvim_win_set_cursor(v.winid(), { open_line, 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
		check(
			(v.footer_text() or ""):find("used ×2 in 2 pkgs", 1, true),
			"badges: in the footer: " .. (v.footer_text() or "")
		)
		toggle("used in (2)")
		check(
			lines():find("cache.New", 1, true) and lines():find("store.Open(name)", 1, true),
			"pkg: a use, with its line"
		)
		toggle("Disk.Put")
		check(lines():find("classify", 1, true) and lines():find("[complex 20]", 1, true), "pkg: a complex call inside")
		check(lines():find("effects: fs, time, go, sync", 1, true), "pkg: what a function does outside")
		toggle("state (3)")
		check(lines():find("written in init, Disk.Put", 1, true), "pkg: state and who writes it")
		toggle("files (2)")
		check(line_of(buf, "flush.go") and lines():find("Background flushing", 1, true), "pkg: a file with its doc")

		-- a constructor is a function like any: its objects in the right pane
		vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, "NewDisk"), 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
		local function objects_text()
			local ow = v.objects_win()
			return ow and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(ow), 0, -1, false), "\n")
				or ""
		end

		vim.wait(20000, function()
			return objects_text():find("parameters (1)", 1, true) ~= nil
		end)

		check(objects_text():find("parameters (1)", 1, true), "pkg: a function's objects: " .. objects_text())

		if id then
			toggle("Store  interface") -- the type, not a signature that names it
			toggle("implementations")
			vim.wait(30000, function()
				return line_of(buf, "Memory", line_of(buf, "implementations")) ~= nil
					and not lines():find("loading…", 1, true)
			end)

			local impl = line_of(buf, "implementations")
			local after = table.concat(vim.api.nvim_buf_get_lines(buf, impl, impl + 3, false), "\n")
			check(after:find("Disk", 1, true) and after:find("Memory", 1, true), "pkg: the implementations: " .. after)
		end

		v.close()
	end

	-- :Wayfinder pkgs: pick a package by name (vim.ui.select without
	-- Telescope), and its view opens
	local offered, picked
	local select = vim.ui.select
	vim.ui.select = function(items, o, cb)
		offered = vim.tbl_map(o.format_item, items)
		for _, e in ipairs(items) do
			if e.rel == "cache" then
				return cb(e)
			end
		end

		cb(nil)
	end

	wayfinder.run("pkgs", {
		on_open = function(x)
			picked = x
		end,
	})
	vim.wait(20000, function()
		return picked ~= nil
	end)

	vim.ui.select = select
	check(offered and #offered == 4, "pkgs: every package offered: " .. vim.inspect(offered))
	check(
		offered and offered[1]:find("^store · store · imported by 2"),
		"pkgs: the most imported first: " .. vim.inspect(offered)
	)
	check(
		picked and vim.api.nvim_buf_get_lines(picked.bufnr, 0, 1, false)[1]:find("cache", 1, true),
		"pkgs: the picked package opens"
	)
	if picked then
		picked.close()
	end

	-- another package, by path
	local w = open_pkg("cache")
	check(w and vim.api.nvim_buf_get_lines(w.bufnr, 0, 1, false)[1]:find("cache", 1, true), "pkg: by its path")
	if w then
		w.close()
	end

	if id then
		local client = vim.lsp.get_client_by_id(id)
		if client then
			stop(client)
		end
	end
end

-- the objects sidebar: beside the code, the objects of the function the
-- cursor is in, following it
do
	vim.cmd("only")
	vim.cmd("filetype on")
	vim.cmd.edit(mod .. "/flowapp/main.go")
	-- loaded by an earlier section, before filetype detection was on
	vim.bo.filetype = "go"
	local src = vim.api.nvim_get_current_win()
	wayfinder.setup({ bin = assert(os.getenv("WAYFINDER_BIN"), "set WAYFINDER_BIN") })
	wayfinder.run("objects")
	local sidebar = require("wayfinder.sidebar")
	local sw = sidebar.win()
	check(sw ~= nil and vim.api.nvim_get_current_win() == src, "sidebar: opens, the cursor stays in the code")
	check(sw and vim.api.nvim_win_get_position(sw)[2] > vim.api.nvim_win_get_position(src)[2], "sidebar: on the right")
	local function text()
		local w = sidebar.win()
		return w and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n") or ""
	end

	local function into(pattern, wait_for)
		local l = line_of(0, pattern)
		vim.api.nvim_win_set_cursor(src, { l + 1, 2 })
		vim.api.nvim_exec_autocmds("CursorMoved", {})
		vim.wait(20000, function()
			return text():find(wait_for, 1, true) ~= nil
		end)

		check(text():find(wait_for, 1, true), "sidebar: inside " .. pattern .. ": " .. text())
	end

	into("func run(", "parameters (2)")
	check(text():find("onSaved", 1, true), "sidebar: run's objects")
	into("func pick(", "memory bool")
	into("func run(", "onSaved")

	-- Enter on an object opens its definition in the code window
	vim.api.nvim_set_current_win(sidebar.win())
	-- the object's own line, not the doc of hooks that mentions it
	for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
		if l:match("^[│%s]*%S+%s+onSaved") then
			vim.api.nvim_win_set_cursor(0, { i, 0 })
		end
	end

	vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
	check(vim.api.nvim_get_current_win() == src, "sidebar: Enter goes to the code window")
	check(vim.api.nvim_get_current_line():find("func onSaved", 1, true), "sidebar: at the definition")

	wayfinder.run("objects")
	check(sidebar.win() == nil and #vim.api.nvim_tabpage_list_wins(0) == 1, "sidebar: the toggle closes it")
end

-- the explorer: :Wayfinder alone opens the module, its commands and its
-- packages, each filled in when opened; gp goes to an entry's package and
-- <C-o> back; gr lists callers; flow starts at the function in the code
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/flowapp/main.go")
	vim.bo.filetype = "go"
	local id
	if vim.fn.executable("gopls") == 1 then
		id = vim.lsp.start({ name = "gopls", cmd = { "gopls" }, root_dir = mod })
		vim.wait(15000, function()
			local c = vim.lsp.get_client_by_id(id)
			return c and c.initialized
		end)
	end

	wayfinder.setup({ bin = assert(os.getenv("WAYFINDER_BIN"), "set WAYFINDER_BIN"), expand = 0 })
	local function open_view(view, o)
		local viewer
		wayfinder.run(
			view,
			vim.tbl_extend("force", o or {}, {
				on_open = function(x)
					viewer = x
				end,
			})
		)
		vim.wait(20000, function()
			return viewer ~= nil
		end)

		return viewer
	end

	-- the view opens at once, saying what it reads, before the CLI answers
	require("wayfinder.cli").reset()
	local loaded
	wayfinder.run(nil, {
		on_open = function(x)
			loaded = x
		end,
	})
	local first = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""
	check(vim.bo.filetype == "wayfinder" and first:find("reading module", 1, true), "reading: open at once: " .. first)
	vim.wait(20000, function()
		return loaded ~= nil
	end)
	check(
		loaded and vim.api.nvim_buf_get_lines(loaded.bufnr, 0, 1, false)[1]:find("commands", 1, true),
		"reading: then the tree"
	)
	if loaded then
		loaded.close()
	end

	local v = open_view(nil)
	check(v ~= nil, "module: :Wayfinder alone opens the module")
	if v then
		local buf = v.bufnr
		local function lines()
			return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
		end

		local first = vim.api.nvim_buf_get_lines(buf, 0, 2, false)
		check(first[1]:find("commands", 1, true), "module: the commands first: " .. first[1])
		check(lines():find("packages (6)", 1, true) and lines():find("flowapp", 1, true), "module: the packages")
		check(lines():find("1 package below", 1, true), "module: a package with packages below it")
		-- a package opens in place into its whole view, from the CLI
		local function wait_for(text)
			vim.wait(20000, function()
				return lines():find(text, 1, true) ~= nil
			end)

			return lines():find(text, 1, true) ~= nil
		end

		vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, "flowapp"), 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		check(wait_for("files (1)"), "module: a package opens into its view: " .. lines():gsub("\n", " | "))
		-- a package with packages below it: its view, then them, in one step
		vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, "1 package below"), 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		check(wait_for("packages below (1)"), "module: the packages below come after the view")
		check(line_of(buf, "packages below (1)") > line_of(buf, "1 package below"), "module: below the package's line")
		-- the commands, the same way
		vim.api.nvim_win_set_cursor(v.winid(), { 1, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		check(wait_for("tool"), "module: the commands open: " .. lines():gsub("\n", " | "))

		-- gp: the package of the entry under the cursor; <C-o> back to it
		vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, "flowapp"), 0 })
		local before = v.position()
		local p
		local run = wayfinder.run
		wayfinder.run = function(view, o)
			o = o or {}
			local user = o.on_open
			o.on_open = function(x)
				p = x
				if user then
					user(x)
				end
			end

			return run(view, o)
		end

		vim.api.nvim_feedkeys("gp", "x", false)
		vim.wait(20000, function()
			return p ~= nil
		end)

		check(p and p.run.view == "pkg", "gp: the package's view opens")
		check(not vim.api.nvim_buf_is_valid(buf), "gp: the module view closed")
		local back
		local pbuf = p.bufnr
		p = nil
		vim.api.nvim_set_current_win(vim.fn.bufwinid(pbuf))
		vim.api.nvim_feedkeys(vim.keycode("<C-o>"), "x", false)
		vim.wait(20000, function()
			back = p
			return p ~= nil and p.run.view == "module"
		end)

		check(back and back.run.view == "module", "back: the module view again")
		if back then
			vim.wait(20000, function()
				return vim.deep_equal(back.position(), before)
			end)

			check(
				vim.deep_equal(back.position(), before),
				"back: where the cursor was: " .. vim.inspect(back.position())
			)
		end

		wayfinder.run = run

		-- gr: who calls a function, from gopls
		if id and back then
			local bbuf = back.bufnr
			local function blines()
				return table.concat(vim.api.nvim_buf_get_lines(bbuf, 0, -1, false), "\n")
			end

			-- the package the cursor came back to opens, then its file
			local function open_line(text)
				vim.wait(20000, function()
					return line_of(bbuf, text) ~= nil
				end)

				if line_of(bbuf, text) then
					vim.api.nvim_win_set_cursor(back.winid(), { line_of(bbuf, text), 0 })
					vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
				end
			end

			open_line("flowapp")
			open_line("files (1)")
			open_line("main.go")
			vim.wait(5000, function()
				return blines():find("(main.Store", 1, true) ~= nil
			end)

			local l
			for i, text in ipairs(vim.api.nvim_buf_get_lines(bbuf, 0, -1, false)) do
				if text:find("save", 1, true) and text:find("(main.Store", 1, true) then
					l = l or i
				end
			end

			check(l ~= nil, "gr: no save in flowapp's files: " .. blines())
			if l then
				vim.api.nvim_win_set_cursor(back.winid(), { l, 0 })
				vim.api.nvim_feedkeys("gr", "x", false)
				vim.wait(30000, function()
					return blines():find("callers (1)", 1, true) ~= nil
				end)

				check(blines():find("callers (1)", 1, true), "gr: save's caller: " .. blines())
				check(blines():find("run", 1, true), "gr: it is run")
			end
		end

		if back then
			back.close()
		end
	end

	-- flow: from the function under the cursor in the code
	if id then
		vim.cmd("only")
		vim.cmd.edit(mod .. "/flowapp/main.go")
		vim.api.nvim_win_set_cursor(0, { line_of(0, "func run(") + 1, 2 })
		local f = open_view("flow")
		check(f ~= nil, "flow: opens at the function under the cursor")
		if f then
			local text = table.concat(vim.api.nvim_buf_get_lines(f.bufnr, 0, -1, false), "\n")
			check(text:find("run", 1, true) and text:find("save", 1, true), "flow: what it calls: " .. text)
			f.close()
		end

		-- without wayfinder-go, or without go: the calls still, by name
		local path = vim.env.PATH
		for _, lacks in ipairs({ "bin", "go" }) do
			if lacks == "bin" then
				wayfinder.setup({ bin = "no-such-wayfinder-go" })
			else
				wayfinder.setup({ bin = os.getenv("WAYFINDER_BIN") })
				vim.env.PATH = ""
			end

			check(wayfinder.missing() == lacks, "without " .. lacks .. ": " .. tostring(wayfinder.missing()))
			vim.cmd("only")
			vim.cmd.edit(mod .. "/flowapp/main.go")
			vim.api.nvim_win_set_cursor(0, { line_of(0, "func run(") + 1, 2 })
			notes = {}
			local w = open_view("flow")
			check(w ~= nil, "without " .. lacks .. ": flow opens")
			if w then
				local text = table.concat(vim.api.nvim_buf_get_lines(w.bufnr, 0, -1, false), "\n")
				check(text:find("save", 1, true), "without " .. lacks .. ": what it calls: " .. text)
				check(#notes == 0, "without " .. lacks .. ": no complaint: " .. table.concat(notes, " | "))
				-- a Go view says what it needs and leaves this one open
				wayfinder.navigate("pkg", {}, w)
				check(not w.is_closed(), "without " .. lacks .. ": the viewer stays")
				check(
					table.concat(notes, " "):find(lacks == "go" and "go is not on PATH" or "not found", 1, true),
					"without " .. lacks .. ": says so: " .. table.concat(notes, " | ")
				)
				w.close()
			end
		end

		vim.env.PATH = path
		wayfinder.setup({ bin = os.getenv("WAYFINDER_BIN") })

		local client = vim.lsp.get_client_by_id(id)
		if client then
			stop(client)
		end
	end

	-- outside a Go module, it says so instead of reading another one
	vim.cmd("only")
	vim.cmd.edit(vim.fn.tempname() .. ".txt")
	notes = {}
	wayfinder.run(nil)
	check(
		table.concat(notes, " "):find("not inside a Go module", 1, true),
		"no module: says so: " .. table.concat(notes, " | ")
	)
end

-- the footer: the entry under the cursor in full, across the float, so
-- what the tree cuts off can be read
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	wayfinder.setup({ bin = assert(os.getenv("WAYFINDER_BIN")) })
	local v = open(nil, 1)
	if v then
		local function footer()
			return v.footer_text() or ""
		end

		vim.api.nvim_win_set_cursor(v.winid(), { line_of(v.bufnr, "tool"), 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = v.bufnr })
		check(
			footer():find("tool", 1, true) and footer():find("a v3 tool", 1, true),
			"footer: the entry in full: " .. footer()
		)
		check(not footer():find("│", 1, true), "footer: no guides")
		vim.api.nvim_win_set_cursor(v.winid(), { line_of(v.bufnr, "site"), 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = v.bufnr })
		check(
			footer():find("site", 1, true) and not footer():find("a v3 tool", 1, true),
			"footer: follows the cursor: " .. footer()
		)
		v.close()
	end
end

-- keys can be changed per window and action: a key, a list, or false;
-- the help shows the keys as they are
do
	local keys = require("wayfinder.keys")
	local merged = keys.merge(keys.defaults, { tree = { toggle = { "t" } } })
	check(vim.deep_equal(merged.tree.toggle, { "t" }), "keys: a list replaces the default list")
	check(merged.tree.activate == "<CR>", "keys: the other actions keep their defaults")

	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	wayfinder.setup({
		bin = assert(os.getenv("WAYFINDER_BIN")),
		keys = { tree = { close = "x", search = false, help = "<F1>" } },
	})
	local v = open(nil, 1)
	if v then
		local function mapped(key)
			return vim.fn.maparg(key, "n", false, true).buffer == 1
		end

		check(mapped("x") and not mapped("q"), "keys: close moved to x")
		check(not mapped("/"), "keys: search has no key")
		check(mapped("<CR>") and mapped("gp"), "keys: the others stay")
		check(
			vim.fn.maparg("gp", "n", false, true).desc == "the package of this entry",
			"keys: described for which-key"
		)
		vim.api.nvim_feedkeys(vim.keycode("<F1>"), "x", false)
		local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
		check(text:find("\nx +close", 1) ~= nil, "keys: the help shows x for close: " .. text)
		check(not text:find("find any entry", 1, true), "keys: no line for search")
		vim.api.nvim_feedkeys("q", "x", false)
		vim.api.nvim_set_current_win(v.winid())
		vim.api.nvim_feedkeys("x", "x", false)
		vim.wait(50)
		check(not vim.api.nvim_buf_is_valid(v.bufnr), "keys: x closes")
	end

	wayfinder.setup({ keys = keys.defaults })
end

-- the panes move on the keys that move between windows: Vim's own, and the
-- user's mappings that run a window move
do
	local keys = require("wayfinder.keys")
	check(vim.tbl_contains(keys.list("<wincmd-l>"), "<C-w>l"), "wincmd: Vim's own key")
	check(keys.list("<wincmd-l>")[1] == "<C-L>", "wincmd: the user's mapping first, for help and hints")
	vim.keymap.set("n", "<M-l>", "<cmd>wincmd l<cr>")
	check(vim.tbl_contains(keys.list("<wincmd-l>"), "<M-l>"), "wincmd: a mapping to :wincmd l")
	vim.keymap.del("n", "<M-l>")
	check(not vim.tbl_contains(keys.list("<wincmd-h>"), "<C-L>"), "wincmd: only that direction")
end

-- peek: the definition under the cursor in a float, from the language
-- server; peeking inside it goes deeper, q comes back, go opens it
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/flowapp/main.go")
	vim.bo.filetype = "go"
	-- as Go's ftplugin sets it, which -u NONE does not load: the doc comment
	-- above a definition is found by it
	vim.bo.commentstring = "// %s"
	local source = vim.api.nvim_get_current_win()
	local peek = require("wayfinder.peek")

	-- without a language server it says so, and opens nothing
	notes = {}
	wayfinder.peek()
	check(peek.win() == nil, "peek: nothing without a language server")
	check(
		table.concat(notes, " "):find("no language server", 1, true),
		"peek: says why: " .. table.concat(notes, " | ")
	)

	if vim.fn.executable("gopls") == 1 then
		local id = vim.lsp.start({ name = "gopls", cmd = { "gopls" }, root_dir = mod })
		vim.wait(15000, function()
			local c = vim.lsp.get_client_by_id(id)
			return c and c.initialized
		end)

		local buf = vim.api.nvim_get_current_buf()
		local call = line_of(buf, "store := pick(")
		local def = line_of(buf, "func pick(")
		local iface = line_of(buf, "type Store interface")
		local function at(line, word)
			local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1]
			vim.api.nvim_win_set_cursor(0, { line, text:find(word, 1, true) - 1 })
		end

		local function peek_at(kind)
			local win
			wayfinder.peek(kind, {
				on_open = function(w)
					win = w
				end,
			})
			vim.wait(15000, function()
				return win ~= nil
			end)

			return win
		end

		at(call, "pick")
		local win = peek_at()
		check(win ~= nil and win == vim.api.nvim_get_current_win(), "peek: a float, with the focus")
		if win then
			check(vim.api.nvim_win_get_config(win).relative ~= "", "peek: it floats")
			check(vim.api.nvim_win_get_cursor(win)[1] == def, "peek: on the definition")
			local top = vim.api.nvim_win_call(win, function()
				return vim.fn.line("w0")
			end)
			check(top == def - 1, "peek: its doc comment shown above it: top " .. top)
			-- pick: one line of comment and seven of function
			check(
				not has_go or vim.api.nvim_win_get_height(win) == 7, -- without it: as high as fits
				"peek: as high as pick: " .. vim.api.nvim_win_get_height(win)
			)
			check(vim.fn.maparg("q", "n", false, true).buffer == 1, "peek: q set on the buffer")

			-- deeper: the type pick returns, in the same float
			at(def, "Store")
			check(peek_at() == win, "peek: inside, the same float")
			check(vim.api.nvim_win_get_cursor(win)[1] == iface, "peek: deeper, on Store")
			local cfg = vim.api.nvim_win_get_config(win)
			local t = type(cfg.title) == "table" and cfg.title[1][1] or tostring(cfg.title)
			check(
				t:find("pick › Store · flowapp/main.go:", 1, true),
				"peek: the title, the way back and where: " .. t
			)
			-- as high as the definition and its doc comment where the Go
			-- grammar says where it ends: Store and one line of comment
			check(
				not has_go or vim.api.nvim_win_get_height(win) == 2,
				"peek: as high as Store: " .. vim.api.nvim_win_get_height(win)
			)

			-- q: back to pick, then closed, the cursor where it was
			vim.api.nvim_feedkeys("q", "x", false)
			check(peek.win() == win and vim.api.nvim_win_get_cursor(win)[1] == def, "peek: q goes back one")
			vim.api.nvim_feedkeys("q", "x", false)
			check(peek.win() == nil and not vim.api.nvim_win_is_valid(win), "peek: q at the first closes")
			check(vim.api.nvim_get_current_win() == source, "peek: back in the code")
			check(vim.api.nvim_win_get_cursor(source)[1] == call, "peek: the cursor untouched")
			check(vim.fn.maparg("q", "n", false, true).buffer ~= 1, "peek: its keys gone again")
		end

		-- the type of a variable: store is a Store
		at(call, "store")
		win = peek_at("type")
		check(win and vim.api.nvim_win_get_cursor(win)[1] == iface, "peek type: the variable's type")

		-- go: the definition, in the window peeked from, the jump in its jumplist
		if win then
			vim.api.nvim_feedkeys("go", "x", false)
			check(peek.win() == nil, "peek go: the float closes")
			check(vim.api.nvim_get_current_win() == source, "peek go: in the window peeked from")
			check(vim.api.nvim_win_get_cursor(source)[1] == iface, "peek go: at the definition")
			vim.api.nvim_feedkeys(vim.keycode("<C-o>"), "x", false)
			check(vim.api.nvim_win_get_cursor(source)[1] == call, "peek go: <C-o> comes back")
		end

		-- leaving the float for another window closes it
		at(call, "pick")
		win = peek_at()
		if win then
			vim.cmd("wincmd p")
			vim.wait(200, function()
				return peek.win() == nil
			end)
			check(peek.win() == nil, "peek: leaving it closes it")
		end

		stop(vim.lsp.get_client_by_id(id))
	end
end

-- hover, laid out: the declaration without fences, the facts under it, a
-- rule, the doc; the link that ends the doc goes to a key
do
	local hover = require("wayfinder.hover")
	local md = table.concat({
		"```go",
		"type Package struct {",
		"\tName string",
		"}",
		"```",
		"",
		"Package mirrors the subset of `go list -json`",
		"output wayfinder reads, see [List](https://example.com/list).",
		"",
		"",
		"[`golist.Package` on pkg.go.dev](https://pkg.go.dev/x/golist#Package)",
	}, "\n")
	local l = hover.layout(md, { "used ×3 in 2 pkgs" }, 80)
	local text = table.concat(l.lines, "\n")
	check(not text:find("```", 1, true), "hover: no fences: " .. text)
	check(l.lines[1] == "type Package struct {", "hover: the declaration first: " .. l.lines[1])
	check(l.lines[4] == "used ×3 in 2 pkgs", "hover: the facts under it: " .. tostring(l.lines[4]))
	check(l.lines[5]:gsub("─", "") == "" and #l.lines[5] > 0, "hover: then a rule: " .. tostring(l.lines[5]))
	check(
		l.lines[6] == "Package mirrors the subset of go list -json output wayfinder reads, see List.",
		"hover: the doc, one paragraph, marks gone: " .. tostring(l.lines[6])
	)
	check(#l.lines == 6, "hover: the closing link out of the text: " .. #l.lines)
	check(l.more == "https://pkg.go.dev/x/golist#Package", "hover: the closing link on a key: " .. tostring(l.more))
	check(l.links[1] and l.links[1][4] == "https://example.com/list", "hover: a link in the text is kept")
	local plain = hover.layout("just words", nil, 80)
	check(#plain.lines == 1 and plain.lines[1] == "just words", "hover: plain text as it is")
end

-- the hover from gopls: Go's facts under the declaration; the hover again
-- goes into it, q closes
if vim.fn.executable("gopls") == 1 then
	vim.cmd("only")
	vim.cmd.edit(mod .. "/flowapp/main.go")
	vim.bo.filetype = "go"
	local hover = require("wayfinder.hover")
	wayfinder.setup({ bin = os.getenv("WAYFINDER_BIN") })
	local id = vim.lsp.start({ name = "gopls", cmd = { "gopls" }, root_dir = mod })
	vim.wait(15000, function()
		local c = vim.lsp.get_client_by_id(id)
		return c and c.initialized
	end)

	local buf = vim.api.nvim_get_current_buf()
	local call = line_of(buf, "store := pick(")
	local text = vim.api.nvim_buf_get_lines(buf, call - 1, call, false)[1]
	vim.api.nvim_win_set_cursor(0, { call, text:find("pick", 1, true) - 1 })
	local source = vim.api.nvim_get_current_win()
	local win
	wayfinder.hover({
		on_open = function(w)
			win = w
		end,
	})
	vim.wait(20000, function()
		return win ~= nil
	end)

	check(win ~= nil, "hover: a float")
	if win then
		local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
		local all = table.concat(lines, "\n")
		check(lines[1] == "func pick(memory bool) Store", "hover: the signature first: " .. lines[1])
		check(lines[2] == "effects: fs", "hover: wayfinder's facts under it: " .. tostring(lines[2]))
		check(not all:find("```", 1, true), "hover: no fences")
		check(all:find("pick chooses where to store", 1, true), "hover: the doc")
		check(vim.api.nvim_get_current_win() == source, "hover: the focus stays in the code")
		local cfg = vim.api.nvim_win_get_config(win)
		local title = type(cfg.title) == "table" and cfg.title[1][1] or ""
		check(title:find("pick · flowapp/main.go", 1, true), "hover: where it is declared: " .. title)

		wayfinder.hover()
		check(vim.api.nvim_get_current_win() == win, "hover: again goes into it")
		vim.api.nvim_feedkeys("q", "x", false)
		check(hover.win() == nil, "hover: q closes")
		check(vim.api.nvim_get_current_win() == source, "hover: back in the code")
	end

	-- q closes it from the code too, and is the code's own q again after
	win = nil
	wayfinder.hover({
		on_open = function(w)
			win = w
		end,
	})
	vim.wait(20000, function()
		return win ~= nil
	end)

	if win then
		check(vim.api.nvim_get_current_win() == source, "hover q: shown beside the code")
		vim.api.nvim_feedkeys("q", "x", false)
		check(hover.win() == nil, "hover q: q in the code closes it")
		check(vim.fn.maparg("q", "n", false, true).buffer ~= 1, "hover q: the code's q is its own again")
		check(vim.fn.reg_recording() == "", "hover q: no macro started")
	end

	-- moving the cursor closes it
	win = nil
	wayfinder.hover({
		on_open = function(w)
			win = w
		end,
	})
	vim.wait(20000, function()
		return win ~= nil
	end)

	if win then
		vim.api.nvim_win_set_cursor(0, { call + 1, 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
		check(hover.win() == nil, "hover: moving on closes it")
	end

	stop(vim.lsp.get_client_by_id(id))
end

-- refs: where a symbol is defined, used and implemented, as a tree; for
-- Go each line says which function it is in
if vim.fn.executable("gopls") == 1 then
	vim.cmd("only")
	vim.cmd.edit(mod .. "/flowapp/main.go")
	vim.bo.filetype = "go"
	wayfinder.setup({ bin = os.getenv("WAYFINDER_BIN") })
	local id = vim.lsp.start({ name = "gopls", cmd = { "gopls" }, root_dir = mod })
	vim.wait(15000, function()
		local c = vim.lsp.get_client_by_id(id)
		return c and c.initialized
	end)

	local buf = vim.api.nvim_get_current_buf()
	local iface = line_of(buf, "type Store interface")
	local text = vim.api.nvim_buf_get_lines(buf, iface - 1, iface, false)[1]
	vim.api.nvim_win_set_cursor(0, { iface, text:find("Store", 1, true) - 1 })
	local v
	wayfinder.run("refs", {
		layout = "float",
		on_open = function(x)
			v = x
		end,
	})
	vim.wait(20000, function()
		return v ~= nil
	end)

	check(v ~= nil, "refs: the view opens")
	if v then
		local lines = table.concat(vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false), "\n")
		check(lines:find("definition (1)", 1, true), "refs: the definition: " .. lines)
		check(lines:find("references (", 1, true), "refs: the references")
		check(lines:find("implementations (2)", 1, true), "refs: memStore and diskStore")
		check(lines:find("flowapp (", 1, true), "refs: by package, from the module")
		check(lines:find("pick", 1, true) and lines:find("save", 1, true), "refs: the function of each use")
		-- what wayfinder knows of a caller: pick touches the file system
		local pick_line
		for i, l in ipairs(vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false)) do
			if l:find("pick", 1, true) and l:find("[effects: fs]", 1, true) then
				pick_line = i
			end
		end

		check(pick_line ~= nil, "refs: a caller's facts: " .. lines)
		-- a caller opens into what it calls: save calls Put
		local save = line_of(v.bufnr, "save")
		if save then
			vim.api.nvim_win_set_cursor(v.winid(), { save, 0 })
			vim.api.nvim_feedkeys("l", "x", false)
			vim.wait(20000, function()
				return line_of(v.bufnr, "Put") ~= nil
			end)
			check(line_of(v.bufnr, "Put") ~= nil, "refs: a caller opens into its calls")
		end

		v.close()
	end

	-- one part alone: the implementations
	v = nil
	wayfinder.run("refs", {
		layout = "float",
		target = "implementations",
		on_open = function(x)
			v = x
		end,
	})
	vim.wait(20000, function()
		return v ~= nil
	end)

	if v then
		local lines = table.concat(vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false), "\n")
		check(lines:find("implementations (2)", 1, true), "refs impl: the implementations")
		check(not lines:find("references", 1, true), "refs impl: alone: " .. lines)
		v.close()
	end

	stop(vim.lsp.get_client_by_id(id))
end

-- flow is not Go's either: any server with a call hierarchy (TS_LS:
-- typescript-language-server, where it is); no wayfinder-go involved
do
	local bin = os.getenv("TS_LS") or "typescript-language-server"
	if vim.fn.executable(bin) == 1 then
		vim.cmd("only")
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		vim.fn.writefile({ "{}" }, dir .. "/tsconfig.json")
		vim.fn.writefile({
			"function a(): number {",
			"  return 1;",
			"}",
			"",
			"function b(): number {",
			"  return a();",
			"}",
			"",
			"export function c(): number {",
			"  return b() + a();",
			"}",
		}, dir .. "/x.ts")
		vim.cmd.edit(dir .. "/x.ts")
		vim.bo.filetype = "typescript"
		local id = vim.lsp.start({
			name = "ts_ls",
			cmd = { bin, "--stdio" },
			root_dir = dir,
			filetypes = { "typescript" },
		})
		vim.wait(20000, function()
			local c = vim.lsp.get_client_by_id(id)
			return c and c.initialized
		end)

		vim.api.nvim_win_set_cursor(0, { 10, 4 })
		notes = {}
		local v
		-- the server may still be reading the project: ask until it answers
		vim.wait(30000, function()
			if not v then
				wayfinder.run("flow", {
					layout = "float",
					on_open = function(x)
						v = x
					end,
				})
				vim.wait(3000, function()
					return v ~= nil
				end)
			end

			return v ~= nil
		end, 500)

		check(v ~= nil, "ts flow: the view opens: " .. table.concat(notes, " | "))
		if v then
			local buf = v.bufnr
			local function text()
				return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
			end

			check(text():find("c", 1, true), "ts flow: from c")
			check(line_of(buf, " b") and line_of(buf, " a"), "ts flow: what c calls: " .. text())
			-- b opens into a
			vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, " b"), 0 })
			vim.api.nvim_feedkeys("l", "x", false)
			vim.wait(10000, function()
				local n = 0
				for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
					if l:find(" a", 1, true) then
						n = n + 1
					end
				end

				return n >= 2
			end)

			local n = 0
			for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
				if l:find(" a", 1, true) then
					n = n + 1
				end
			end

			check(n >= 2, "ts flow: b opens into a: " .. text())
			-- gr: who calls a
			vim.api.nvim_win_set_cursor(v.winid(), { line_of(buf, " a"), 0 })
			vim.api.nvim_feedkeys("gr", "x", false)
			vim.wait(10000, function()
				return line_of(buf, "callers") ~= nil
			end)
			check(line_of(buf, "callers") ~= nil, "ts flow: gr lists the callers: " .. text())
			check(
				not table.concat(notes, " "):find("wayfinder-go", 1, true),
				"ts flow: no wayfinder-go: " .. table.concat(notes, " | ")
			)
			v.close()
		end

		-- flow callers: who calls the function, at once
		vim.api.nvim_win_set_cursor(0, { 2, 4 })
		v = nil
		wayfinder.run("flow", {
			layout = "float",
			target = "callers",
			on_open = function(x)
				v = x
			end,
		})
		vim.wait(10000, function()
			return v ~= nil and line_of(v.bufnr, "callers") ~= nil
		end)
		check(
			v and line_of(v.bufnr, "callers (2)") ~= nil,
			"ts flow callers: b and c call a: "
				.. (v and table.concat(vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false), "\n") or "no view")
				.. " | "
				.. table.concat(notes, " | ")
		)
		if v then
			v.close()
		end

		stop(vim.lsp.get_client_by_id(id))
	end
end

-- peek and hover are not Go's: with another language's server they work
-- the same, without the Go facts (LUA_LS: lua-language-server, where it is)
do
	local bin = os.getenv("LUA_LS") or "lua-language-server"
	if vim.fn.executable(bin) == 1 then
		vim.cmd("only")
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		vim.fn.writefile({
			"-- greet says hello to name.",
			"---@param name string",
			"local function greet(name)",
			'\treturn "hi " .. name',
			"end",
			"",
			'return greet("x")',
		}, dir .. "/greet.lua")
		vim.cmd.edit(dir .. "/greet.lua")
		vim.bo.filetype = "lua"
		vim.bo.commentstring = "-- %s"
		local id = vim.lsp.start({ name = "lua_ls", cmd = { bin }, root_dir = dir })
		vim.wait(20000, function()
			local c = vim.lsp.get_client_by_id(id)
			return c and c.initialized
		end)

		vim.api.nvim_win_set_cursor(0, { 7, 8 })
		local win
		-- the server may still be reading the file: ask until it answers
		vim.wait(20000, function()
			if not win then
				wayfinder.peek(nil, {
					on_open = function(w)
						win = w
					end,
				})
				vim.wait(1000, function()
					return win ~= nil
				end)
			end

			return win ~= nil
		end, 500)

		check(win ~= nil, "lua peek: a float")
		if win then
			check(vim.api.nvim_win_get_cursor(win)[1] == 3, "lua peek: on the definition")
			-- the Lua grammar comes with Neovim: the function and its comments
			check(
				vim.api.nvim_win_get_height(win) == 5,
				"lua peek: as high as greet: " .. vim.api.nvim_win_get_height(win)
			)
			vim.api.nvim_feedkeys("q", "x", false)
		end

		win = nil
		vim.api.nvim_win_set_cursor(0, { 7, 8 })
		wayfinder.hover({
			on_open = function(w)
				win = w
			end,
		})
		vim.wait(20000, function()
			return win ~= nil
		end)

		check(win ~= nil, "lua hover: a float")
		if win then
			local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
			local all = table.concat(lines, "\n")
			check(lines[1]:find("function greet", 1, true), "lua hover: the declaration first: " .. lines[1])
			check(not all:find("```", 1, true), "lua hover: no fences: " .. all)
			check(not all:find("effects", 1, true), "lua hover: no Go facts")
			require("wayfinder.hover").close()
		end

		-- refs: lines by number, as they are
		vim.api.nvim_win_set_cursor(0, { 3, 15 })
		local v
		wayfinder.run("refs", {
			layout = "float",
			on_open = function(x)
				v = x
			end,
		})
		vim.wait(20000, function()
			return v ~= nil
		end)

		check(v ~= nil, "lua refs: the view opens")
		if v then
			local lines = table.concat(vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false), "\n")
			check(lines:find("references (1)", 1, true), "lua refs: the one call: " .. lines)
			check(lines:find("line 7", 1, true) and lines:find('return greet("x")', 1, true), "lua refs: by line")
			check(lines:find("greet.lua (1)", 1, true), "lua refs: by file")
			v.close()
		end

		stop(vim.lsp.get_client_by_id(id))
	end
end

-- impact: what the changes of a branch touch, from a repository of its own
if vim.fn.executable("git") == 1 then
	vim.cmd("only")
	local dir = vim.fn.tempname()
	vim.fn.system({ "cp", "-r", root .. "/internal/impact/testdata/impactmod", dir })
	local function git(...)
		vim.fn.system(
			vim.list_extend({ "git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com" }, { ... })
		)
	end

	vim.fn.writefile({ "# app", "", "keeps keys" }, dir .. "/NOTES.md")
	vim.fn.writefile({ "gone" }, dir .. "/gone.txt")
	git("init", "-q", "-b", "main")
	git("add", ".")
	git("commit", "-q", "-m", "start")
	vim.fn.writefile({ "# app", "", "keeps all keys" }, dir .. "/NOTES.md")
	vim.fn.delete(dir .. "/gone.txt")
	vim.fn.writefile(vim.list_extend(vim.fn.readfile(dir .. "/go.mod"), { "// a note" }), dir .. "/go.mod")
	local store = dir .. "/store/store.go"
	local src = table.concat(vim.fn.readfile(store), "\n")
	src = src:gsub("nil, 0o644", "[]byte(k), 0o644"):gsub(
		"func old%(%) {}",
		"// Count is new.\nfunc Count() int { return len(few()) }\n\nfunc few() []string { return Names() }"
	)
	vim.fn.writefile(vim.split(src, "\n"), store)
	vim.cmd.edit(store)
	wayfinder.setup({ bin = os.getenv("WAYFINDER_BIN") })
	local v
	wayfinder.run("impact", {
		layout = "float",
		on_open = function(x)
			v = x
		end,
	})
	vim.wait(30000, function()
		return v ~= nil
	end)

	check(v ~= nil, "impact: the view opens")
	if v then
		local text = table.concat(vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false), "\n")
		check(text:find("since main", 1, true), "impact: since where: " .. text)
		check(text:find("changed (4 functions)", 1, true), "impact: what changed: " .. text)
		check(text:find("app run", 1, true), "impact: the command it reaches")
		check(text:find("TestSave", 1, true), "impact: the test that reaches it")

		-- what no test reaches: exported functions as a warning, the rest as info
		check(text:find("untested (1)", 1, true), "impact: untested: " .. text)
		check(
			text:find("untested, minor (1)", 1, true) and text:find("[unexported]", 1, true),
			"impact: minor: " .. text
		)

		-- the code pane shows what changed: the new line marked in the file,
		-- the old one above it; d hides and shows it
		local ns = require("wayfinder.diff").ns
		local function marks()
			local out = { new = {}, old = {} }
			for _, m in ipairs(vim.api.nvim_buf_get_extmarks(vim.fn.bufnr(store), ns, 0, -1, { details = true })) do
				if m[4].line_hl_group then
					out.new[#out.new + 1] = vim.api.nvim_buf_get_lines(vim.fn.bufnr(store), m[2], m[2] + 1, false)[1]
				end

				for _, l in ipairs(m[4].virt_lines or {}) do
					out.old[#out.old + 1] = vim.trim(l[1][1])
				end
			end

			return out
		end

		local function select(entry)
			vim.api.nvim_set_current_win(v.winid())
			vim.api.nvim_win_set_cursor(v.winid(), { line_of(v.bufnr, entry), 0 })
			v.preview()
		end

		select("write [modified]")
		vim.wait(5000, function()
			return #marks().new > 0
		end)
		local first = vim.api.nvim_win_get_cursor(v.code_win())[1]
		check(
			vim.api.nvim_buf_get_lines(vim.fn.bufnr(store), first - 1, first, false)[1]:find("[]byte(k)", 1, true),
			"impact diff: at the first change: " .. first
		)
		local m = marks()
		check(
			vim.tbl_contains(m.old, "return os.WriteFile(k, nil, 0o644)"),
			"impact diff: the old line: " .. vim.inspect(m)
		)
		check(
			vim.tbl_contains(m.new, "\treturn os.WriteFile(k, []byte(k), 0o644)"),
			"impact diff: the new line: " .. vim.inspect(m)
		)
		check(not vim.tbl_contains(m.new, "package store"), "impact diff: only what changed: " .. vim.inspect(m))
		vim.api.nvim_feedkeys("d", "x", false)
		check(#marks().new == 0 and #marks().old == 0, "impact diff: d hides it")
		vim.api.nvim_feedkeys("d", "x", false)
		check(#marks().new > 0, "impact diff: d shows it again")

		-- other files: all of them, with what changed; go.mod first, a warning
		check(text:find("other files (3)", 1, true), "impact: other files: " .. text)
		check(line_of(v.bufnr, "go.mod") < line_of(v.bufnr, "NOTES.md"), "impact: warnings first: " .. text)
		select("NOTES.md")
		local md = vim.fn.bufnr(dir .. "/NOTES.md")
		vim.wait(5000, function()
			return #vim.api.nvim_buf_get_extmarks(md, ns, 0, -1, {}) > 0
		end)
		check(#vim.api.nvim_buf_get_extmarks(md, ns, 0, -1, {}) == 2, "impact: the change in NOTES.md")
		check(vim.api.nvim_win_get_cursor(v.code_win())[1] == 3, "impact: NOTES.md at its change")
		select("gone.txt")
		vim.wait(5000, function()
			return vim.api.nvim_win_get_buf(v.code_win()) ~= md
		end)
		check(
			vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(v.code_win()), 0, -1, false)[1] == "gone",
			"impact: the deleted file"
		)

		-- a deleted function: its old code, which is no file to open
		select("old [deleted]")
		local shown_buf
		vim.wait(5000, function()
			shown_buf = vim.api.nvim_win_get_buf(v.code_win())
			return shown_buf ~= vim.fn.bufnr(store) and vim.api.nvim_buf_get_lines(shown_buf, 0, 1, false)[1] ~= "gone"
		end)
		local at_old = vim.api.nvim_win_get_cursor(v.code_win())[1]
		check(
			vim.api.nvim_buf_get_lines(shown_buf, at_old - 1, at_old, false)[1] == "func old() {}",
			"impact diff: the deleted function"
		)
		v.focus_code()
		notes = {}
		v.open()
		check(not v.is_closed() and table.concat(notes, " "):find("deleted", 1, true), "impact diff: nothing to open")
		v.focus_tree()

		-- t runs the tests that reach the changes, and shows how they went
		local function shown()
			return table.concat(vim.api.nvim_buf_get_lines(v.bufnr, 0, -1, false), "\n")
		end

		local function test()
			vim.api.nvim_set_current_win(v.winid())
			vim.api.nvim_feedkeys("t", "x", false)
			check(v.testing ~= nil, "impact t: the tests run")
			vim.wait(60000, function()
				return v.testing == nil
			end)
		end

		notes = {}
		test()
		check(shown():find("[passed]", 1, true), "impact t: passed: " .. shown() .. table.concat(notes, " | "))
		check(not shown():find("failures", 1, true), "impact t: no failures")
		check(
			table.concat(notes, " "):find("tests: 1 passed", 1, true),
			"impact t: says so: " .. table.concat(notes, " | ")
		)
		check(
			table.concat(notes, " "):find("go.mod changed, which can affect any test", 1, true),
			"impact t: go.mod wants the full suite: " .. table.concat(notes, " | ")
		)

		local test_file = dir .. "/store/store_test.go"
		local before = vim.fn.readfile(test_file)
		vim.fn.writefile(
			vim.split((table.concat(before, "\n"):gsub("_ = Save", 't.Error("no luck")\n\t_ = Save')), "\n"),
			test_file
		)
		test()
		check(
			shown():find("[failed]", 1, true) and not shown():find("[passed]", 1, true),
			"impact t: failed: " .. shown()
		)
		check(shown():find("failures (1)", 1, true) and shown():find("no luck", 1, true), "impact t: why: " .. shown())
		local at = line_of(v.bufnr, "no luck")
		if at then
			vim.api.nvim_win_set_cursor(v.winid(), { at, 0 })
			local loc = v.tree:get_node().item.loc
			check(loc and loc.file == test_file and loc.line == 6, "impact t: where: " .. vim.inspect(loc))
		end

		-- mended, the failures go
		vim.fn.writefile(before, test_file)
		test()
		check(
			shown():find("[passed]", 1, true) and not shown():find("failures", 1, true),
			"impact t: again: " .. shown()
		)
		select("write [modified]")
		v.close()
		vim.wait(200)
		check(#marks().new == 0 and #marks().old == 0, "impact diff: gone with the view")
	end

	-- the refs it can compare with, from the repository
	git("tag", "v1.0.0")
	check(
		vim.deep_equal(vim.fn.getcompletion("Wayfinder impact v", "cmdline"), { "v1.0.0" }),
		"complete: impact's refs: " .. vim.inspect(vim.fn.getcompletion("Wayfinder impact v", "cmdline"))
	)
end

-- completion: the views, then what a view takes and the layouts, narrowed
-- to what is typed
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	wayfinder.setup({ bin = os.getenv("WAYFINDER_BIN") })
	for line, want in pairs({
		["im"] = { "impact" },
		["pkg v3app"] = { "v3app", "v3app/sub" },
		["pkg split v3app/"] = { "v3app/sub" },
		["pkg v3app s"] = { "split" },
		["flow ca"] = { "callers" },
		["refs impl"] = { "implementations" },
		["peek "] = { "definition", "type" },
		["cmds split "] = {},
		["hover "] = {},
	}) do
		local got = vim.fn.getcompletion("Wayfinder " .. line, "cmdline")
		check(vim.deep_equal(got, want), ("complete: %q: %s"):format(line, vim.inspect(got)))
	end
end

-- many warnings are one message
do
	notes = {}
	local many = {}
	for i = 1, 12 do
		many[i] = "w" .. i
	end

	require("wayfinder.cli").warn({ warnings = many })
	require("wayfinder.cli").warn({})
	check(
		#notes == 1 and notes[1]:find("w10\n… and 2 more", 1, true) and not notes[1]:find("w11", 1, true),
		"warnings: one message: " .. vim.inspect(notes)
	)
end

-- plugin and binary must speak the same protocol: an older binary (without
-- `version`) and one of another protocol are refused, saying what to do
do
	vim.cmd("only")
	vim.cmd.edit(mod .. "/v3app/main.go")
	local real = wayfinder.bin_version(os.getenv("WAYFINDER_BIN"))
	check(real and real.protocol == wayfinder.protocol, "version: the real binary speaks the protocol")
	local old, why = wayfinder.bin_version("/bin/true")
	check(old == nil and why:find("older than this plugin", 1, true), "version: an old binary: " .. tostring(why))
	local fake = vim.fn.tempname()
	vim.fn.writefile({ "#!/bin/sh", 'echo "wayfinder-go 9.9.9 (protocol 99)"' }, fake)
	vim.fn.setfperm(fake, "rwx------")
	wayfinder.setup({ bin = fake })
	notes = {}
	local opened = false
	wayfinder.run("cmds", {
		on_open = function()
			opened = true
		end,
	})
	vim.wait(500)
	check(not opened, "version: another protocol opens nothing")
	check(
		table.concat(notes, " "):find("protocol 99, this plugin " .. wayfinder.protocol, 1, true),
		"version: says which: " .. table.concat(notes, " | ")
	)
	wayfinder.setup({ bin = os.getenv("WAYFINDER_BIN") })
end

if failures > 0 then
	os.exit(1)
end

print("viewer test ok")
os.exit(0)
