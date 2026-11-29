-- The objects sidebar: a window on the right, beside the code you edit,
-- with the objects of the Go function the cursor is in. It follows the
-- cursor, as the objects pane of the viewer follows the tree.
local NuiTree = require("nui.tree")

local M = {}

-- one sidebar per Neovim: win, buf, tree, the function shown (key), the
-- window the code is edited in, and what keeps it up to date
local s = {}

local function valid()
	return s.win and vim.api.nvim_win_is_valid(s.win)
end

-- the function around row/col of buf: the line of its name and the name,
-- from the Go treesitter grammar, or from gofmt's layout without it.
-- without the grammar: gofmt puts every declaration at the start of a
-- line, so the function the cursor is in is the nearest `func` line above
-- it, unless a `}` at the start of a line comes first (then it is between
-- functions)
local function enclosing_by_lines(buf, row)
	local lines = vim.api.nvim_buf_get_lines(buf, 0, row + 1, false)
	for i = #lines, 1, -1 do
		local text = lines[i]
		local name = text:match("^func%s*%b()%s*([%w_]+)") or text:match("^func%s+([%w_]+)")
		if name then
			return i, name
		end

		if i ~= #lines and text:match("^}") then
			return nil
		end
	end
end

local function enclosing(buf, row, col)
	local ok, parser = pcall(vim.treesitter.get_parser, buf, "go")
	if not ok or not parser then
		return enclosing_by_lines(buf, row)
	end

	parser:parse()
	local node = vim.treesitter.get_node({ bufnr = buf, pos = { row, col }, ignore_injections = true })
	while node do
		local t = node:type()
		if t == "function_declaration" or t == "method_declaration" then
			local name = node:field("name")[1]
			if not name then
				return nil
			end

			return name:range() + 1, vim.treesitter.get_node_text(name, buf)
		end

		node = node:parent()
	end

	return nil
end

M.enclosing = enclosing

local function render(title, items, note)
	if not valid() then
		return
	end

	s.ids.n = 0
	s.tree:set_nodes(require("wayfinder.tree").build(items, s.ids))
	for _, n in ipairs(s.tree:get_nodes()) do
		n:expand()
	end

	s.tree:render()
	local bar = "%#WayfinderObjects# " .. title:gsub("%%", "%%%%")
	if note then
		bar = bar .. " %#WayfinderBadge#[" .. note .. "]"
	end

	vim.wo[s.win].winbar = bar
end

local function show(f, name, note)
	if f.error then
		return render(name or "objects", { { label = f.error, kind = "unresolved" } }, note)
	end

	local objects = f.objects or { label = "objects (0)", children = {} }
	render(("%s · %s"):format(f.name or name or "?", objects.label), objects.children or {}, note)
end

--- Shows the objects of the function at the cursor of the current window,
--- unless it is shown already.
function M.update()
	if not valid() then
		return
	end

	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_get_current_buf()
	if win == s.win or vim.bo[buf].filetype ~= "go" then
		return
	end

	s.source_win = win
	local file = vim.api.nvim_buf_get_name(buf)
	local cursor = vim.api.nvim_win_get_cursor(win)
	local line, name = enclosing(buf, cursor[1] - 1, cursor[2])
	if not line then
		return -- between functions: the last one stays
	end

	-- the CLI reads the file from disk; until it is saved, lines may differ
	local note = vim.bo[buf].modified and "unsaved: as on disk" or nil
	local key = file .. ":" .. line .. ":" .. tostring(note)
	if key == s.key then
		return
	end

	s.key = key
	local funcs = require("wayfinder.funcs")
	local loc = { file = file, line = line }
	local f = funcs.get(loc)
	if f then
		return show(f, name, note)
	end

	render(name or "objects", { { label = "loading…", kind = "outside" } }, note)
	local wf = require("wayfinder")
	local root = vim.fs.root(buf, "go.mod") or vim.fs.dirname(file)
	funcs.fetch({ loc }, { bin = wf.config.bin, root = root }, function(err)
		if s.key ~= key then
			return -- the cursor has moved on
		end

		if err then
			return render(name or "objects", { { label = err, kind = "unresolved" } }, note)
		end

		show(funcs.get(loc) or { error = "nothing known about this function" }, name, note)
	end)
end

-- <CR> on a group opens or closes it; on an object, its definition opens
-- in the window the code is edited in
local function enter()
	local node = s.tree:get_node()
	if not node then
		return
	end

	if #node:get_child_ids() > 0 then
		if node:is_expanded() then
			node:collapse()
		else
			node:expand()
		end

		return s.tree:render()
	end

	local loc = node.item.loc
	if not loc then
		return
	end

	local win = s.source_win
	if not (win and vim.api.nvim_win_is_valid(win)) then
		vim.cmd("wincmd p")
		win = vim.api.nvim_get_current_win()
	end

	vim.api.nvim_set_current_win(win)
	if vim.api.nvim_buf_get_name(0) ~= loc.file then
		vim.cmd.edit(vim.fn.fnameescape(loc.file))
	end

	pcall(vim.api.nvim_win_set_cursor, win, { loc.line, math.max((loc.col or 1) - 1, 0) })
	vim.cmd("normal! zz")
end

function M.close()
	if s.group then
		pcall(vim.api.nvim_del_augroup_by_id, s.group)
	end

	if s.timer then
		s.timer:stop()
		s.timer:close()
	end

	if valid() then
		vim.api.nvim_win_close(s.win, true)
	end

	s = {}
end

---@param opts? { width?: integer }
function M.open(opts)
	if valid() then
		return
	end

	opts = opts or {}
	local back = vim.api.nvim_get_current_win()
	vim.cmd("botright vsplit")
	s.win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_width(s.win, opts.width or 50)
	s.buf = vim.api.nvim_create_buf(false, true)
	vim.bo[s.buf].bufhidden = "wipe"
	vim.bo[s.buf].filetype = "wayfinder"
	vim.api.nvim_win_set_buf(s.win, s.buf)
	pcall(vim.api.nvim_buf_set_name, s.buf, "wayfinder://objects")
	for k, v in pairs(require("wayfinder.tree").win_opts) do
		vim.wo[s.win][0][k] = v
	end

	vim.wo[s.win].winfixwidth = true
	s.ids = { n = 0 }
	s.tree = NuiTree({
		bufnr = s.buf,
		nodes = {},
		prepare_node = function(node)
			return require("wayfinder.tree").render_line(node, false)
		end,
		get_node_id = function(node)
			return node.id
		end,
	})
	require("wayfinder.keys").bind(s.buf, "sidebar", { activate = enter, close = M.close })
	render("objects", { { label = "move into a Go function", kind = "outside" } })

	-- follow the cursor, a moment after it stops, as the viewer's pane does
	s.timer = vim.uv.new_timer()
	s.group = vim.api.nvim_create_augroup("wayfinder_sidebar", { clear = true })
	vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "BufEnter" }, {
		group = s.group,
		callback = function()
			s.timer:stop()
			s.timer:start(150, 0, vim.schedule_wrap(M.update))
		end,
	})
	-- a saved file is read anew: its functions and docs may have changed
	vim.api.nvim_create_autocmd("BufWritePost", {
		group = s.group,
		pattern = "*.go",
		callback = function()
			require("wayfinder.funcs").reset()
			require("wayfinder.godoc").reset()
			s.key = nil
			M.update()
		end,
	})
	vim.api.nvim_create_autocmd("WinClosed", {
		group = s.group,
		pattern = tostring(s.win),
		callback = function()
			vim.schedule(M.close)
		end,
	})

	if vim.api.nvim_win_is_valid(back) then
		vim.api.nvim_set_current_win(back)
	end

	M.update()
end

function M.toggle(opts)
	if valid() then
		return M.close()
	end

	M.open(opts)
end

--- The sidebar's window, or nil (for tests).
function M.win()
	return valid() and s.win or nil
end

return M
