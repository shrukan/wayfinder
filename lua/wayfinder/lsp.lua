-- What the peek and the hover ask the language servers, and the parts of a
-- float they share. Any server that answers will do, not only gopls.
local M = {}

--- The answers of every server attached to buf that has method, at the
--- cursor of win: cb({client, result}…), or cb(nil, why) without a server.
--- extra is added to the parameters ({context = …} for references).
function M.request(buf, win, method, cb, extra)
	if #vim.lsp.get_clients({ bufnr = buf, method = method }) == 0 then
		return cb(nil, ("no language server here answers %s"):format(method))
	end

	vim.lsp.buf_request_all(buf, method, function(client)
		return vim.tbl_extend("force", vim.lsp.util.make_position_params(win, client.offset_encoding), extra or {})
	end, function(results)
		local ids = vim.tbl_keys(results)
		table.sort(ids)
		local out = {}
		for _, id in ipairs(ids) do
			local client = vim.lsp.get_client_by_id(id)
			if client and results[id].result then
				out[#out + 1] = { client = client, result = results[id].result }
			end
		end

		cb(out)
	end)
end

--- The places a definition-like method names, each place once, as
--- {file, line, col} (1-based, col in bytes).
function M.locations(buf, win, method, cb, extra)
	M.request(buf, win, method, function(answers, err)
		if not answers then
			return cb(nil, err)
		end

		local items, seen = {}, {}
		for _, a in ipairs(answers) do
			local res = a.result
			if res.uri or res.targetUri then
				res = { res }
			end

			for _, it in ipairs(vim.lsp.util.locations_to_items(res, a.client.offset_encoding)) do
				local key = it.filename .. ":" .. it.lnum .. ":" .. it.col
				if not seen[key] then
					seen[key] = true
					items[#items + 1] = { file = it.filename, line = it.lnum, col = it.col }
				end
			end
		end

		cb(items)
	end, extra)
end

-- the kinds of symbol that are functions: Method, Constructor, Function
local function_kinds = { [6] = true, [9] = true, [12] = true }

local function contains(range, pos)
	local s, e = range.start, range["end"]
	if pos.line < s.line or pos.line > e.line then
		return false
	end

	return not (pos.line == s.line and pos.character < s.character)
		and not (pos.line == e.line and pos.character > e.character)
end

--- The function the cursor of win is in, from the document's symbols:
--- cb({name, file, line, col}) of its name (1-based, col in bytes), or
--- cb(nil, why).
function M.enclosing_function(buf, win, cb)
	M.request(buf, win, "textDocument/documentSymbol", function(answers, err)
		if not answers then
			return cb(nil, err)
		end

		local file = vim.api.nvim_buf_get_name(buf)
		for _, a in ipairs(answers) do
			local enc = a.client.offset_encoding
			local params = vim.lsp.util.make_position_params(win, enc)
			local pos = params.position
			local best
			local function walk(symbols)
				for _, s in ipairs(symbols or {}) do
					local range = s.range or (s.location and s.location.range)
					if range and contains(range, pos) then
						-- the innermost function: later finds are deeper (children)
						-- or, flat, smaller
						if function_kinds[s.kind] then
							local start = (s.selectionRange or range).start
							best = { name = s.name, start = start }
						end

						walk(s.children)
					end
				end
			end

			walk(a.result)
			if best then
				local text = vim.api.nvim_buf_get_lines(buf, best.start.line, best.start.line + 1, false)[1] or ""
				local ok, col = pcall(vim.str_byteindex, text, enc, best.start.character, false)
				return cb({
					name = best.name,
					file = file,
					line = best.start.line + 1,
					col = (ok and col or best.start.character) + 1,
				})
			end
		end

		cb(nil, "the cursor is not in a function")
	end)
end

--- file as the reader knows it: from the root of its module or repository,
--- else from the working directory or home
function M.short_path(file)
	local root = vim.fs.root(file, { "go.mod", ".git" })
	if root and vim.startswith(file, root .. "/") then
		return file:sub(#root + 2)
	end

	return vim.fn.fnamemodify(file, ":~:.")
end

--- The border of wayfinder's small floats: the user's 'winborder', or
--- rounded.
function M.border()
	return vim.o.winborder ~= "" and vim.o.winborder or "rounded"
end

return M
