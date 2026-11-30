-- References: where the symbol under the cursor is defined, used and
-- implemented, from the language server, as a tree for the viewer. What a
-- language adds (wayfinder.lang) shapes it: for Go the uses gather by
-- package, each under the function it is in, which opens into what it
-- calls and, with gr, who calls it, with what wayfinder knows of it. A
-- language without that gets its files and their lines.
local M = {}

local langs = require("wayfinder.lang")

-- facts are read for this many groups (packages) at most: each is a run
-- of the CLI the first time
local max_fact_groups = 8

-- the lines of a file, from its buffer where it is loaded
local function reader()
	local cache = {}
	return function(file, lnum)
		local buf = vim.fn.bufnr(file)
		if buf > 0 and vim.api.nvim_buf_is_loaded(buf) then
			return vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
		end

		if cache[file] == nil then
			local ok, lines = pcall(vim.fn.readfile, file)
			cache[file] = ok and lines or {}
		end

		return cache[file][lnum] or ""
	end
end

-- the entries of places, and the language of each (by entry): one per
-- function the places are in, where the language knows it (the uses inside
-- counted, the first shown), else one per place. declarations: the places
-- are declarations themselves (definition, implementations), named by
-- what is there
local function entries(places, read, ctx, declarations)
	local out, lang_of, by_func = {}, {}, {}
	for _, p in ipairs(places) do
		local lang = langs.of(p.file)
		local code = vim.trim(read(p.file, p.line))
		local fn = not declarations and lang.enclosing(read, p.file, p.line) or nil
		local key = fn and (p.file .. ":" .. fn.line)
		if key and by_func[key] then
			by_func[key].uses = by_func[key].uses + 1
		else
			local e
			if fn then
				e = {
					label = fn.name,
					kind = lang.callable and "call" or "site",
					-- the function, for its signature, calls and callers; the
					-- use, for the code pane
					loc = { file = p.file, line = fn.line, col = fn.col },
					use = p,
					lazy = lang.callable or nil,
				}
				by_func[key] = e
			else
				local word = read(p.file, p.line):sub(p.col):match("^[%w_]+")
				e = { label = declarations and word or ("line " .. p.line), kind = "site", loc = p }
			end

			e.detail = code
			e.uses = 1
			e.plain = lang.name ~= "go"
			e.test = lang.is_test(p.file) or nil
			e.group = lang.group(p.file, ctx.root)
			lang_of[e] = lang
			out[#out + 1] = e
		end
	end

	for _, e in ipairs(out) do
		e.badges = {}
		if e.uses > 1 then
			e.badges[#e.badges + 1] = "×" .. e.uses
		end

		if e.test then
			e.badges[#e.badges + 1] = "test"
		end
	end

	-- tests last, then in reading order
	table.sort(out, function(a, b)
		if (a.test or false) ~= (b.test or false) then
			return not a.test
		end

		if a.loc.file ~= b.loc.file then
			return a.loc.file < b.loc.file
		end

		return a.loc.line < b.loc.line
	end)

	return out, lang_of
end

-- entries under what they gather by: the language's groups (Go's
-- packages), else their files; and which of the two it was
local function gather(es)
	local nodes, order = {}, {}
	local by_group = false
	for _, e in ipairs(es) do
		local key, label, kind
		if e.group then
			key, label, kind, by_group = "g:" .. e.group, e.group, "package", true
		else
			key, label, kind = "f:" .. e.loc.file, require("wayfinder.lsp").short_path(e.loc.file), "file"
		end

		if not nodes[key] then
			nodes[key] = { label = label, kind = kind, loc = e.use or e.loc, children = {} }
			order[#order + 1] = key
		end

		table.insert(nodes[key].children, e)
	end

	local out = {}
	for _, key in ipairs(order) do
		local n = nodes[key]
		n.label = ("%s (%d)"):format(n.label, #n.children)
		local all_tests = true
		for _, e in ipairs(n.children) do
			all_tests = all_tests and e.test == true
		end

		n.badges = all_tests and { "test" } or nil
		out[#out + 1] = n
	end

	return out, by_group and "packages" or "files"
end

local asks = {
	{ "definition", "textDocument/definition" },
	{ "references", "textDocument/references", { context = { includeDeclaration = false } } },
	{ "implementations", "textDocument/implementation" },
}

M.parts = { "definition", "references", "implementations" }

-- the tree, once what is known of its functions is in: the definition's,
-- and those of the callers in as many packages as is cheap
local function build(found, read, ctx, cb)
	local roots, total = {}, 0
	local wanted, groups_seen, groups = {}, {}, 0
	for _, part in ipairs(M.parts) do
		local places = found[part]
		if places and #places > 0 then
			total = total + #places
			local es, lang_of = entries(places, read, ctx, part ~= "references")
			if part == "definition" then
				for _, e in ipairs(es) do
					local lang = lang_of[e]
					e.label = ctx.name ~= "" and ctx.name or e.label
					-- a function defined here opens like any other
					local fn = lang.enclosing(read, e.loc.file, e.loc.line)
					if lang.callable and fn and fn.line == e.loc.line then
						e.kind, e.lazy = "func", true
					end

					wanted[#wanted + 1] = { e, lang }
				end

				roots[#roots + 1] = { label = ("definition (%d)"):format(#es), kind = "group", children = es }
			else
				for _, e in ipairs(es) do
					if e.kind == "call" then
						local g = e.group or e.loc.file
						if not groups_seen[g] then
							groups_seen[g] = true
							groups = groups + 1
						end

						if groups <= max_fact_groups then
							wanted[#wanted + 1] = { e, lang_of[e] }
						end
					end
				end

				local nodes, unit = gather(es)
				local label = ("%s (%d)"):format(part, #places)
				if #nodes > 1 then
					label = ("%s (%d in %d %s)"):format(part, #places, #nodes, unit)
				end

				roots[#roots + 1] = { label = label, kind = "group", children = nodes }
			end
		end
	end

	-- what each language knows of its declarations, asked once per language
	local by_lang, order = {}, {}
	for _, w in ipairs(wanted) do
		if not by_lang[w[2]] then
			by_lang[w[2]] = {}
			order[#order + 1] = w[2]
		end

		table.insert(by_lang[w[2]], w[1])
	end

	local pending = #order
	if pending == 0 then
		return cb({ view = "refs", roots = roots }, total)
	end

	for _, lang in ipairs(order) do
		local es = by_lang[lang]
		local locs = vim.tbl_map(function(e)
			return { file = e.loc.file, line = e.loc.line }
		end, es)
		-- the project being edited: nothing outside it (Go's standard library)
		lang.facts(locs, ctx.root, function(facts)
			for i, e in ipairs(es) do
				vim.list_extend(e.badges, facts[i] or {})
			end

			pending = pending - 1
			if pending == 0 then
				cb({ view = "refs", roots = roots }, total)
			end
		end)
	end
end

--- Asks the servers of the current buffer, at its cursor, then calls
--- cb(doc, total) with the tree, or cb(nil, why) without a server.
---@param only? string one of M.parts: that group alone
function M.collect(cb, only)
	local asked = vim.tbl_filter(function(a)
		return not only or a[1] == only
	end, asks)
	local buf = vim.api.nvim_get_current_buf()
	local win = vim.api.nvim_get_current_win()
	local file = vim.api.nvim_buf_get_name(buf)
	local ctx = {
		name = vim.fn.expand("<cword>"),
		root = langs.of(file).root(file) or vim.uv.cwd(),
	}
	local lsp = require("wayfinder.lsp")
	local found, pending, any_server = {}, #asked, false
	for _, a in ipairs(asked) do
		lsp.locations(buf, win, a[2], function(items)
			if items then
				any_server = true
				found[a[1]] = items
			end

			pending = pending - 1
			if pending > 0 then
				return
			end

			if not any_server then
				return cb(nil, "no language server here answers textDocument/references")
			end

			build(found, reader(), ctx, cb)
		end, a[3])
	end
end

return M
