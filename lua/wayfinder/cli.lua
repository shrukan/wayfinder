-- Runs wayfinder-go and keeps what it printed for the session, so opening a
-- package again, or going back to a view, is instant. A saved Go file may
-- change any of it, so a save forgets everything.
local M = {}

local cache = {}

function M.reset()
	cache = {}
end

vim.api.nvim_create_autocmd("BufWritePost", {
	group = vim.api.nvim_create_augroup("wayfinder_cli", { clear = true }),
	pattern = "*.go",
	callback = M.reset,
})

--- Runs `bin args[1] -C root args[2..]` and calls cb(doc) or cb(nil, err)
--- on the main loop.
---@param bin string
---@param args string[] the view and its arguments, as ["pkg", "<path>"]
---@param root string any directory of the module
---@param fresh? boolean run it even when known: what it reads changes
--- without a Go file being saved (impact: a commit, another branch)
function M.run(bin, args, root, cb, fresh)
	local cmd = { bin, args[1], "-C", root }
	for i = 2, #args do
		cmd[#cmd + 1] = args[i]
	end

	local key = table.concat(cmd, "\0")
	if cache[key] and not fresh then
		local doc = cache[key]
		return vim.schedule(function()
			cb(doc)
		end)
	end

	vim.system(
		cmd,
		{ text = true },
		vim.schedule_wrap(function(res)
			if res.code ~= 0 then
				local err = vim.trim(res.stderr or "")
				return cb(nil, err ~= "" and err or ("exited with " .. res.code))
			end

			local ok, doc = pcall(vim.json.decode, res.stdout, { luanil = { object = true, array = true } })
			if not ok then
				return cb(nil, "could not read the CLI's output: " .. doc)
			end

			cache[key] = doc
			cb(doc)
		end)
	)
end

-- how many warnings one message holds
local max_warnings = 10

--- Says what went wrong while a document was read, in one message.
function M.warn(doc)
	local all = doc.warnings or {}
	if #all == 0 then
		return
	end

	local lines = vim.list_slice(all, 1, max_warnings)
	if #all > max_warnings then
		lines[#lines + 1] = ("… and %d more"):format(#all - max_warnings)
	end

	vim.notify("wayfinder: " .. table.concat(lines, "\n"), vim.log.levels.WARN)
end

--- The badges of a package view's entries at loc (file and line of a
--- declaration's name), each once: what wayfinder knows of it.
function M.badges_at(doc, loc)
	local out, seen = {}, {}
	local function walk(nodes)
		for _, n in ipairs(nodes or {}) do
			if n.kind ~= "package" and n.loc and n.loc.file == loc.file and n.loc.line == loc.line then
				for _, b in ipairs(n.badges or {}) do
					if not seen[b] then
						seen[b] = true
						out[#out + 1] = b
					end
				end
			end

			walk(n.children)
		end
	end

	walk(doc.roots)
	return out
end

--- What wayfinder knows of the Go declarations at locs, from the views of
--- their packages (each read once, and kept for the session): cb(facts),
--- facts[i] the badges of locs[i], or nil where its package could not be
--- read. Only declarations inside the module at root.
---@param locs table[] {file, line}
function M.facts(bin, locs, root, cb)
	local by_dir, dirs = {}, {}
	for i, loc in ipairs(locs) do
		if root and vim.startswith(loc.file, root .. "/") then
			local dir = vim.fs.dirname(loc.file)
			if not by_dir[dir] then
				by_dir[dir] = {}
				dirs[#dirs + 1] = dir
			end

			table.insert(by_dir[dir], i)
		end
	end

	local facts, pending = {}, #dirs
	if pending == 0 or vim.fn.executable(bin) ~= 1 then
		return vim.schedule(function()
			cb(facts)
		end)
	end

	for _, dir in ipairs(dirs) do
		M.run(bin, { "pkg", dir }, root, function(doc)
			for _, i in ipairs(by_dir[dir]) do
				facts[i] = doc and M.badges_at(doc, locs[i]) or nil
			end

			pending = pending - 1
			if pending == 0 then
				cb(facts)
			end
		end)
	end
end

--- The entries a document fills an entry with: a package's groups when it
--- describes one package, else its roots.
function M.children(doc)
	local roots = doc.roots or {}
	if #roots == 1 and roots[1].kind == "package" then
		return roots[1].children or {}, roots[1]
	end

	return roots, nil
end

return M
