-- Peek: the definition of the symbol under the cursor, in a float over the
-- code, from the language server; any server that answers
-- textDocument/definition will do, not only gopls. The float shows the
-- file's own buffer, so what is peeked at can be edited and saved there.
-- Peeking again from inside the float shows the next definition in its
-- place; q goes back one, and closes the float at the first.
local M = {}

-- the open peek: its window, the window peeked from, the definitions shown
-- (items, index), the ones before (stack), the buffers its keys are set on
-- (mapped) and the buffers it loaded (loaded)
local s

local methods = {
	definition = "textDocument/definition",
	type = "textDocument/typeDefinition",
}

local function notify(msg, level)
	vim.notify("wayfinder: " .. msg, level or vim.log.levels.INFO)
end

local function valid()
	return s ~= nil and vim.api.nvim_win_is_valid(s.win)
end

-- where the float goes: below the cursor line of the window peeked from,
-- over its text (not its number column), or above the line when there is
-- more room there; want lines high where they fit
local function geometry(source, want)
	local info = vim.fn.getwininfo(source)[1]
	local line = vim.api.nvim_win_call(source, vim.fn.winline)
	local below, above = info.height - line - 2, line - 3
	local h, row
	if below >= math.min(want, 8) or below >= above then
		h = math.max(math.min(want, below), 1)
		row = line
	else
		h = math.max(math.min(want, above), 1)
		row = line - 1 - h - 2
	end

	return {
		relative = "win",
		win = source,
		row = row,
		col = info.textoff,
		width = math.max(info.width - info.textoff - 2, 20),
		height = h,
	}
end

-- a buffer for file. A file open in another Neovim has a swap file; it
-- loads here without the ATTENTION prompt and is shown read-only, as in the
-- viewer's code pane
local function show(win, file)
	local buf = vim.fn.bufadd(file)
	local loaded = vim.api.nvim_buf_is_loaded(buf)
	local shortmess = vim.o.shortmess
	vim.opt.shortmess:append("A")
	local ok, err = pcall(vim.api.nvim_win_set_buf, win, buf)
	vim.o.shortmess = shortmess
	if not ok then
		return nil, tostring(err)
	end

	if not loaded then
		s.loaded[buf] = true
		if require("wayfinder.tree").held_elsewhere(file) then
			vim.bo[buf].readonly = true
		end
	end

	return buf
end

local function max_height()
	return require("wayfinder").config.peek.height
end

-- the last line of the definition at line/col: the end of the largest
-- syntax node that starts on its line (the declaration, not just its name),
-- from the buffer's treesitter parser; nil without one
local function last_line(buf, line, col)
	local ok, parser = pcall(vim.treesitter.get_parser, buf, nil, { error = false })
	if not ok or not parser then
		return nil
	end

	parser:parse()
	local node =
		vim.treesitter.get_node({ bufnr = buf, pos = { line - 1, math.max(col - 1, 0) }, ignore_injections = true })
	if not node then
		return nil
	end

	while true do
		local parent = node:parent()
		if not parent or not parent:parent() or parent:start() ~= line - 1 then
			break
		end

		node = parent
	end

	local end_row, end_col = select(3, node:range())
	-- a range that ends at column 0 ends with the line before
	return end_col == 0 and end_row or end_row + 1
end

-- the line a definition is shown from: its doc comment above it as well,
-- as far as half the float
local function top_of(buf, line, height)
	local prefix = vim.trim((vim.bo[buf].commentstring or ""):match("^(.-)%%s") or "")
	if prefix == "" then
		return line
	end

	local top = line
	while top > 1 and line - top < math.floor(height / 2) do
		local text = vim.api.nvim_buf_get_lines(buf, top - 2, top - 1, false)[1] or ""
		if not vim.startswith(vim.trim(text), prefix) then
			break
		end

		top = top - 1
	end

	return top
end

-- " run › pick · flowapp/main.go:59 ": the symbols peeked at, the way
-- back that q takes, then where the one shown is
local function title()
	local trail = {}
	for _, e in ipairs(s.stack) do
		trail[#trail + 1] = e.name
	end

	trail[#trail + 1] = s.name
	-- gd in the float may have gone elsewhere: its file, then
	local it = s.items[s.index]
	local buf = vim.api.nvim_win_get_buf(s.win)
	local file = vim.api.nvim_buf_get_name(buf)
	local rel = require("wayfinder.lsp").short_path(file)
	local parts = { table.concat(trail, " › "), file == it.file and ("%s:%d"):format(rel, it.line) or rel }
	if #s.items > 1 then
		parts[#parts + 1] = ("%d/%d"):format(s.index, #s.items)
	end

	if vim.bo[buf].readonly then
		parts[#parts + 1] = "[RO]"
	end

	return " " .. table.concat(parts, " · ") .. " "
end

local function footer()
	local keys = require("wayfinder.keys")
	local parts = {
		{ "close", #s.stack > 0 and "back" or "close" },
		{ "open", "open" },
		{ "vsplit", "vsplit" },
		{ "split", "split" },
	}
	if #s.items > 1 then
		parts[#parts + 1] = { "next", "next" }
	end

	return keys.hint("peek", parts)
end

local function decorate()
	local cfg = vim.api.nvim_win_get_config(s.win)
	cfg.title, cfg.title_pos = title(), "center"
	local hint = footer()
	if hint ~= "" then
		cfg.footer, cfg.footer_pos = hint, "right"
	end

	vim.api.nvim_win_set_config(s.win, cfg)
end

-- the definition at s.index, in the float, the cursor on it
local function place()
	local it = s.items[s.index]
	local buf, err = show(s.win, it.file)
	if not buf then
		return notify(err, vim.log.levels.WARN)
	end

	-- the float as high as the definition, its doc comment included, where
	-- the parser knows where it ends; as high as it may be where not
	local line = math.min(it.line, vim.api.nvim_buf_line_count(buf))
	local top = top_of(buf, line, max_height())
	local last = last_line(buf, line, it.col)
	local want = last and math.max(last - top + 1, 1) or max_height()
	local cfg = vim.api.nvim_win_get_config(s.win)
	local g = geometry(s.source, math.min(want, max_height()))
	cfg.row, cfg.col, cfg.width, cfg.height = g.row, g.col, g.width, g.height
	vim.api.nvim_win_set_config(s.win, cfg)
	vim.api.nvim_win_call(s.win, function()
		vim.fn.winrestview({ topline = top, lnum = line, col = math.max(it.col - 1, 0) })
	end)

	decorate()
end

-- the peek's keys, set on the buffer the float shows while it shows it and
-- removed after, so the file's own mappings are untouched; a key the buffer
-- maps itself is left alone
local actions = {}

local function map(buf)
	if s.mapped[buf] then
		return
	end

	s.mapped[buf] = {}
	for key, m in pairs(require("wayfinder.keys").map("peek", actions)) do
		if vim.fn.maparg(key, "n", false, true).buffer ~= 1 then
			vim.keymap.set("n", key, m[1], { buffer = buf, nowait = true, silent = true, desc = m[2] })
			table.insert(s.mapped[buf], key)
		end
	end
end

local function unmap(state, buf)
	for _, key in ipairs(state.mapped[buf] or {}) do
		pcall(vim.keymap.del, "n", key, { buffer = buf })
	end

	state.mapped[buf] = nil
end

--- Closes the peek. Buffers it loaded only to show them are unloaded again,
--- unless they were changed or are shown elsewhere.
function M.close()
	local state = s
	if not state then
		return
	end

	s = nil
	pcall(vim.api.nvim_del_augroup_by_id, state.group)
	for buf in pairs(state.mapped) do
		unmap(state, buf)
	end

	if vim.api.nvim_win_is_valid(state.win) then
		vim.api.nvim_win_close(state.win, true)
	end

	for buf in pairs(state.loaded) do
		if
			vim.api.nvim_buf_is_valid(buf)
			and not vim.bo[buf].modified
			and not vim.bo[buf].buflisted
			and #vim.fn.win_findbuf(buf) == 0
		then
			pcall(vim.api.nvim_buf_delete, buf, {})
		end
	end

	if vim.api.nvim_win_is_valid(state.source) then
		vim.api.nvim_set_current_win(state.source)
	end
end

-- q: back to the definition peeked at before, or close
function actions.close()
	local last = table.remove(s.stack)
	if not last then
		return M.close()
	end

	s.items, s.index, s.name = last.items, last.index, last.name
	place()
	vim.api.nvim_win_call(s.win, function()
		vim.fn.winrestview(last.view)
	end)
end

local function cycle(step)
	if #s.items > 1 then
		s.index = (s.index - 1 + step) % #s.items + 1
		place()
	end
end

function actions.next()
	cycle(1)
end

function actions.prev()
	cycle(-1)
end

-- the file of the float, where the cursor is in it, in the window peeked
-- from (or a split or tab of it); the jump is in the jumplist there. A
-- split goes right of it or below, whatever 'splitright' says: beside the
-- code it was peeked from, in reading order
local function open_with(cmd)
	local buf = vim.api.nvim_win_get_buf(s.win)
	local file = vim.api.nvim_buf_get_name(buf)
	local cursor = vim.api.nvim_win_get_cursor(s.win)
	s.loaded[buf] = nil
	M.close()
	vim.cmd("normal! m'")
	local ok, err = pcall(vim.cmd, cmd .. " " .. vim.fn.fnameescape(file))
	if not ok then
		return notify(tostring(err), vim.log.levels.WARN)
	end

	pcall(vim.api.nvim_win_set_cursor, 0, cursor)
	vim.cmd("normal! zz")
end

function actions.open()
	open_with("edit")
end

function actions.vsplit()
	open_with("rightbelow vsplit")
end

function actions.split()
	open_with("rightbelow split")
end

function actions.tab()
	open_with("tabedit")
end

local function start(source, items, name)
	local buf = vim.fn.bufadd(items[1].file)
	local cfg = geometry(source, max_height())
	cfg.border = require("wayfinder.lsp").border()
	cfg.zindex = 60
	local shortmess = vim.o.shortmess
	vim.opt.shortmess:append("A")
	local loaded = vim.api.nvim_buf_is_loaded(buf)
	local ok, win = pcall(vim.api.nvim_open_win, buf, true, cfg)
	vim.o.shortmess = shortmess
	if not ok then
		return notify(tostring(win), vim.log.levels.WARN)
	end

	s = {
		win = win,
		source = source,
		items = items,
		index = 1,
		name = name,
		stack = {},
		mapped = {},
		loaded = loaded and {} or { [buf] = true },
	}
	vim.wo[win].number = true
	vim.wo[win].relativenumber = false
	vim.wo[win].cursorline = true
	vim.wo[win].signcolumn = "no"
	vim.wo[win].foldenable = false
	vim.wo[win].winhighlight = "FloatBorder:WayfinderBorder,CursorLine:WayfinderCursorLine"
	s.group = vim.api.nvim_create_augroup("wayfinder_peek", { clear = true })
	-- the keys follow the buffer the float shows (gd or <C-o> in it may
	-- change it), and leaving the float closes it
	vim.api.nvim_create_autocmd("BufEnter", {
		group = s.group,
		callback = function(a)
			if valid() and vim.api.nvim_get_current_win() == s.win then
				map(a.buf)
				decorate()
			end
		end,
	})
	vim.api.nvim_create_autocmd("BufLeave", {
		group = s.group,
		callback = function(a)
			if valid() and vim.api.nvim_get_current_win() == s.win then
				unmap(s, a.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd("WinLeave", {
		group = s.group,
		callback = function()
			if valid() and vim.api.nvim_get_current_win() == s.win then
				local source = s.source
				vim.schedule(function()
					-- closing returns to the window peeked from; leaving for
					-- another one stays there
					local here = vim.api.nvim_get_current_win()
					M.close()
					if here ~= source and vim.api.nvim_win_is_valid(here) then
						vim.api.nvim_set_current_win(here)
					end
				end)
			end
		end,
	})
	vim.api.nvim_create_autocmd("WinClosed", {
		group = s.group,
		pattern = tostring(win),
		callback = function()
			vim.schedule(M.close)
		end,
	})

	if not loaded and require("wayfinder.tree").held_elsewhere(items[1].file) then
		vim.bo[buf].readonly = true
	end

	map(buf)
	place()
end

--- Peeks at the definition (kind "definition") or the type's definition
--- (kind "type") of the symbol under the cursor. From inside the peek, the
--- next definition is shown in its place.
---@param kind? "definition"|"type"
---@param opts? { on_open?: fun(win: integer) } on_open gets the float (for tests)
function M.open(kind, opts)
	kind = kind or "definition"
	opts = opts or {}
	local method = methods[kind]
	if not method then
		return notify(("unknown peek %q (have: definition, type)"):format(kind), vim.log.levels.ERROR)
	end

	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_get_current_buf()
	local inside = valid() and win == s.win
	local name = vim.fn.expand("<cword>")
	local before = inside and s or nil
	require("wayfinder.lsp").locations(buf, win, method, function(items, err)
		if not items then
			return notify(err, vim.log.levels.WARN)
		end

		if #items == 0 then
			return notify(("no %s found here"):format(kind == "type" and "type definition" or "definition"))
		end

		if inside then
			if s ~= before or not valid() then
				return -- closed while the server was asked
			end

			s.stack[#s.stack + 1] = {
				items = s.items,
				index = s.index,
				name = s.name,
				view = vim.api.nvim_win_call(s.win, vim.fn.winsaveview),
			}
			s.items, s.index, s.name = items, 1, name
			place()
		else
			if not vim.api.nvim_win_is_valid(win) then
				return
			end

			M.close()
			vim.api.nvim_set_current_win(win)
			start(win, items, name)
		end

		if opts.on_open and valid() then
			opts.on_open(s.win)
		end
	end)
end

--- The peek's window, or nil (for tests).
function M.win()
	return valid() and s.win or nil
end

return M
