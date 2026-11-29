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
function M.run(bin, args, root, cb)
	local cmd = { bin, args[1], "-C", root }
	for i = 2, #args do
		cmd[#cmd + 1] = args[i]
	end

	local key = table.concat(cmd, "\0")
	if cache[key] then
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
