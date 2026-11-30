-- The doc comment of a Go declaration, read from the lines above it: what
-- a function is for, without asking gopls.
local M = {}

local cache = {}

--- Forgets files read so far; the viewer calls it when it opens.
function M.reset()
	cache = {}
end

local function lines(file)
	local buf = vim.fn.bufnr(file)
	if buf > 0 and vim.api.nvim_buf_is_loaded(buf) then
		return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	end

	if cache[file] == nil then
		local ok, ls = pcall(vim.fn.readfile, file)
		cache[file] = ok and ls or {}
	end

	return cache[file]
end

--- The doc comment above line lnum (1-based) of file, as lines without //.
--- Directives such as //go:generate are not part of it, as in go/doc.
---@return string[]
function M.doc(file, lnum)
	if not require("wayfinder.lang").of(file).analyzed then
		return {}
	end

	local ls = lines(file)
	local out = {}
	for i = lnum - 1, 1, -1 do
		local raw = ls[i]
		local text = raw and raw:match("^%s*//(.*)$")
		if not text then
			break
		end

		if not text:match("^[%w_%-]+:%S") then
			table.insert(out, 1, (text:gsub("^ ", "")))
		end
	end

	-- a directive often follows a blank comment line; drop what that leaves
	while #out > 0 and vim.trim(out[#out]) == "" do
		table.remove(out)
	end

	return out
end

--- The comment at the end of line lnum: how a struct field, or a constant
--- or variable in a group, is often documented.
function M.trailing(file, lnum)
	local line = lines(file)[lnum] or ""
	-- the last // that is not inside a string literal is good enough here
	local code, comment = line:match('^([^"`]*)//%s?(.*)$')
	if code and vim.trim(code) ~= "" and comment and vim.trim(comment) ~= "" then
		return { comment }
	end

	return {}
end

--- The first sentence of a doc comment, as go/doc's synopsis takes it.
function M.synopsis(doc)
	local text = vim.trim((table.concat(doc, " "):gsub("%s+", " ")))
	if text == "" then
		return nil
	end

	return text:match("^(.-%.)%s") or text
end

return M
