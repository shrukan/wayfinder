-- What a function calls, from the language server's call hierarchy (gopls
-- for Go), as tree items the viewer adds on demand. Only calls into the module are listed one by one;
-- the rest are counted. An interface method has no body to call from, so
-- its children are its implementations instead.
local M = {}

local function notify_err(msg)
	vim.notify("wayfinder: " .. msg, vim.log.levels.WARN)
end

--- The language server with a call hierarchy for file (its filetype) in
--- the project at root, or nil: gopls for Go, whichever answers for the
--- rest.
function M.client(root, file)
	local ft = file and vim.filetype.match({ filename = file }) or nil
	local fitting = {}
	for _, c in ipairs(vim.lsp.get_clients({ method = "textDocument/prepareCallHierarchy" })) do
		local fts = c.config and c.config.filetypes
		if not ft or not fts or vim.tbl_contains(fts, ft) then
			fitting[#fitting + 1] = c
		end
	end

	for _, c in ipairs(fitting) do
		local dir = c.root_dir or (c.config and c.config.root_dir)
		if dir and (vim.startswith(root, dir) or vim.startswith(dir, root)) then
			return c
		end
	end

	return fitting[1]
end

-- the file an entry is about, for its server
local function file_of(item)
	if item.hierarchy then
		return vim.uri_to_fname(item.hierarchy.uri)
	end

	return item.loc and item.loc.file or nil
end

local no_client =
	"no language server with a call hierarchy for this file (for Go: open a file of the module, so gopls runs)"

local function request(client, method, params, cb)
	local buf = next(client.attached_buffers or {}) or 0
	local ok = client:request(method, params, function(err, result)
		cb(err, result)
	end, buf)
	if not ok then
		cb({ message = client.name .. " refused " .. method })
	end
end

-- one line of a file, 1-based, from its buffer when loaded
local function line_text(file, lnum, cache)
	local buf = vim.fn.bufnr(file)
	if buf > 0 and vim.api.nvim_buf_is_loaded(buf) then
		return vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
	end

	cache[file] = cache[file] or vim.fn.readfile(file)
	return cache[file][lnum] or ""
end

-- `(T).Name` for a method, from the receiver in its declaration line, so
-- two implementations of one method can be told apart
local function label(name, decl)
	local recv = decl:match("^%s*func%s*%(([^)]*)%)")
	if not recv then
		return name
	end

	local typ = vim.trim(recv):match("([%*%w_%.%[%]]+)$") or recv
	return "(" .. typ .. ")." .. name
end

local function loc_of(item)
	local start = item.selectionRange.start
	return { file = vim.uri_to_fname(item.uri), line = start.line + 1, col = start.character + 1 }
end

-- gopls's detail is "import/path • file.go"; inside the module, the path
-- relative to it says enough
local function short_detail(detail, module)
	local path = (detail or ""):match("^(.-) •") or detail or ""
	if module and module ~= "" then
		if path == module then
			return "."
		end

		path = path:gsub("^" .. vim.pesc(module) .. "/", "")
	end

	return path
end

local function inside(file, root)
	return vim.startswith(vim.fn.fnamemodify(file, ":p"), vim.fn.fnamemodify(root, ":p"))
end

local function call_item(target, ctx, cache, extra)
	local loc = loc_of(target)
	local decl = line_text(loc.file, loc.line, cache)
	local go = loc.file:match("%.go$") ~= nil
	local item = {
		label = go and label(target.name, decl) or target.name,
		kind = "call",
		detail = short_detail(target.detail, ctx.module),
		loc = loc,
		hierarchy = target,
		badges = {},
		lazy = true,
	}
	-- a Go interface method is declared without func: its children will be
	-- its implementations
	if go and not decl:match("^%s*func") then
		item.badges[#item.badges + 1] = "interface"
		item.interface = true
	end

	for k, val in pairs(extra or {}) do
		item[k] = val
	end

	return item
end

-- an implementing type, which the call hierarchy has nothing for: named by
-- the identifier at its location
local function type_item(file, pos, ctx)
	local text = vim.fn.readfile(file, "", pos.line + 1)[pos.line + 1] or ""
	local name = text:sub(pos.character + 1):match("^[%w_]+") or "?"
	local dir = vim.fn.fnamemodify(file, ":h")
	if ctx.root and dir:sub(1, #ctx.root + 1) == ctx.root .. "/" then
		dir = dir:sub(#ctx.root + 2)
	end

	return {
		label = name,
		kind = "type",
		detail = dir,
		loc = { file = file, line = pos.line + 1, col = pos.character + 1 },
	}
end

local function implementations(client, item, ctx, cb)
	-- from a call (gopls named it already) or from an entry's location
	local h = item.hierarchy
	local uri, position
	if h then
		uri, position = h.uri, h.selectionRange.start
	elseif item.loc then
		uri = vim.uri_from_fname(item.loc.file)
		position = { line = item.loc.line - 1, character = math.max(item.loc.col - 1, 0) }
	else
		return cb({})
	end

	request(client, "textDocument/implementation", {
		textDocument = { uri = uri },
		position = position,
	}, function(err, locs)
		if err then
			return cb(nil, err.message)
		end

		locs = locs or {}
		local out, pending, cache = {}, 0, {}
		local function done()
			table.sort(out, function(a, b)
				return a.label < b.label
			end)

			cb(out)
		end

		for _, l in ipairs(locs) do
			local file = vim.uri_to_fname(l.uri or l.targetUri)
			if inside(file, ctx.root) then
				pending = pending + 1
				local start = (l.range or l.targetSelectionRange).start
				request(client, "textDocument/prepareCallHierarchy", {
					textDocument = { uri = l.uri or l.targetUri },
					position = start,
				}, function(_, items)
					if items and items[1] then
						local impl = call_item(items[1], ctx, cache)
						impl.kind = "impl"
						out[#out + 1] = impl
					else
						out[#out + 1] = type_item(file, start, ctx)
					end

					pending = pending - 1
					if pending == 0 then
						done()
					end
				end)
			end
		end

		if pending == 0 then
			done()
		end
	end)
end

local function outgoing(client, hierarchy, ctx, cb)
	request(client, "callHierarchy/outgoingCalls", { item = hierarchy }, function(err, calls)
		if err then
			return cb(nil, err.message)
		end

		local out, outside, cache = {}, 0, {}
		for _, c in ipairs(calls or {}) do
			local file = vim.uri_to_fname(c.to.uri)
			if inside(file, ctx.root) then
				local first = c.fromRanges[1] and c.fromRanges[1].start or { line = 0, character = 0 }
				local item = call_item(c.to, ctx, cache, { order = first.line * 10000 + first.character })
				if #c.fromRanges > 1 then
					table.insert(item.badges, 1, "×" .. #c.fromRanges)
				end

				out[#out + 1] = item
			else
				outside = outside + 1
			end
		end

		-- in the order the calls appear in the body: reading order
		table.sort(out, function(a, b)
			return a.order < b.order
		end)

		if outside > 0 then
			out[#out + 1] = {
				label = ("%d call%s outside the %s"):format(
					outside,
					outside == 1 and "" or "s",
					ctx.module and "module" or "project"
				),
				kind = "outside",
			}
		end

		cb(out)
	end)
end

--- Loads the children of item: what it calls or, for an interface method,
--- its implementations. cb(items) or cb(nil, err).
---@param item table a tree item with loc, and hierarchy once gopls named it
---@param ctx { root: string, module?: string }
function M.children(item, ctx, cb)
	local client = M.client(ctx.root, file_of(item))
	if not client then
		return cb(nil, no_client)
	end

	if item.interface then
		return implementations(client, item, ctx, cb)
	end

	if item.hierarchy then
		return outgoing(client, item.hierarchy, ctx, cb)
	end

	local loc = item.loc
	if not loc then
		return cb({})
	end

	request(client, "textDocument/prepareCallHierarchy", {
		textDocument = { uri = vim.uri_from_fname(loc.file) },
		position = { line = loc.line - 1, character = math.max(loc.col - 1, 0) },
	}, function(err, items)
		if err then
			return cb(nil, err.message)
		end

		if not (items and items[1]) then
			return cb({})
		end

		item.hierarchy = items[1]
		outgoing(client, items[1], ctx, cb)
	end)
end

-- the call hierarchy item of an entry: the one gopls named, or prepared
-- from where the entry is
local function hierarchy_of(client, item, cb)
	if item.hierarchy then
		return cb(item.hierarchy)
	end

	local loc = item.loc
	if not loc then
		return cb(nil, "this entry has no place in the code")
	end

	request(client, "textDocument/prepareCallHierarchy", {
		textDocument = { uri = vim.uri_from_fname(loc.file) },
		position = { line = loc.line - 1, character = math.max(loc.col - 1, 0) },
	}, function(err, items)
		if err then
			return cb(nil, err.message)
		end

		if not (items and items[1]) then
			return cb(nil, client.name .. " knows no function here")
		end

		item.hierarchy = items[1]
		cb(items[1])
	end)
end

--- Loads who calls item, inside the module: each a call that opens further
--- into what it calls. cb(items) or cb(nil, err).
---@param item table a tree item of a function, with loc
---@param ctx { root: string, module?: string }
function M.callers(item, ctx, cb)
	local client = M.client(ctx.root, file_of(item))
	if not client then
		return cb(nil, no_client)
	end

	hierarchy_of(client, item, function(h, err)
		if not h then
			return cb(nil, err)
		end

		request(client, "callHierarchy/incomingCalls", { item = h }, function(e, calls)
			if e then
				return cb(nil, e.message)
			end

			local out, cache = {}, {}
			for _, c in ipairs(calls or {}) do
				local file = vim.uri_to_fname(c.from.uri)
				if inside(file, ctx.root) then
					local caller = call_item(c.from, ctx, cache)
					if #c.fromRanges > 1 then
						table.insert(caller.badges, 1, "×" .. #c.fromRanges)
					end

					out[#out + 1] = caller
				end
			end

			table.sort(out, function(a, b)
				if a.loc.file ~= b.loc.file then
					return a.loc.file < b.loc.file
				end

				return a.loc.line < b.loc.line
			end)

			cb(out)
		end)
	end)
end

M.notify_err = notify_err

return M
