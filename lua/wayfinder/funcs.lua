-- Signatures and objects of functions, from `wayfinder-go func`: one call
-- for a batch of positions, kept for the session.
local M = {}

local cache = {}

local function key(loc)
	return loc.file .. ":" .. loc.line
end

--- Forgets what was fetched; the viewer calls it when it opens.
function M.reset()
	cache = {}
end

-- whether wayfinder-go reads the language of file
local function analyzed(file)
	return require("wayfinder.lang").of(file).analyzed
end

--- What is known about the function declared at loc, or nil (always, for
--- a language wayfinder-go does not read).
function M.get(loc)
	return loc and analyzed(loc.file) and cache[key(loc)] or nil
end

--- Fetches the functions at locs not known yet, in one call of the CLI,
--- then calls cb(err) on the main loop.
---@param locs table[] {file, line} positions of function names
---@param ctx { bin: string, root: string }
function M.fetch(locs, ctx, cb)
	local args, asked = {}, {}
	for _, loc in ipairs(locs) do
		local k = key(loc)
		if cache[k] == nil and not asked[k] and analyzed(loc.file) then
			asked[k] = true
			args[#args + 1] = k
		end
	end

	-- without wayfinder-go nothing is known: names do
	if #args == 0 or vim.fn.executable(ctx.bin) ~= 1 or vim.fn.executable("go") ~= 1 then
		return vim.schedule(function()
			cb(nil)
		end)
	end

	local cmd = vim.list_extend({ ctx.bin, "func", "-C", ctx.root }, args)
	vim.system(
		cmd,
		{ text = true },
		vim.schedule_wrap(function(res)
			if res.code ~= 0 then
				local err = vim.trim(res.stderr or "")
				return cb(err ~= "" and err or ("exited with " .. res.code))
			end

			local ok, doc = pcall(vim.json.decode, res.stdout, { luanil = { object = true, array = true } })
			if not ok then
				return cb("could not read the CLI's output: " .. doc)
			end

			for _, f in ipairs(doc.funcs or {}) do
				cache[f.file .. ":" .. f.line] = f
			end

			cb(nil)
		end)
	)
end

return M
