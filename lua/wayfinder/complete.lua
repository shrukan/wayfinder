-- Completion of :Wayfinder: the views, then what each view takes (a
-- package, a ref, a part) and the layouts, narrowed to what is typed.
local M = {}

-- the names of the module's packages, by module root, until a Go file is
-- saved: `go list` takes a moment on a large module
local packages = {}

vim.api.nvim_create_autocmd("BufWritePost", {
	group = vim.api.nvim_create_augroup("wayfinder_complete", { clear = true }),
	pattern = "*.go",
	callback = function()
		packages = {}
	end,
})

-- what cmd prints, or nil where it fails or takes too long: completing
-- blocks the editor, and never complains
local function output(cmd, timeout)
	local ok, res = pcall(function()
		return vim.system(cmd, { text = true }):wait(timeout)
	end)

	return ok and res.code == 0 and res.stdout or nil
end

-- as pkg takes them: the path inside the module, its root by import path
local function module_packages()
	local wf = require("wayfinder")
	local root = wf.module_of()
	if not root then
		return {}
	end

	if not packages[root] then
		local ok, graph = pcall(vim.json.decode, output({ wf.config.bin, "pkgs", "-C", root }, 5000) or "")
		if not ok or type(graph) ~= "table" then
			return {}
		end

		local names = {}
		for _, p in ipairs(graph.packages or {}) do
			local inside = vim.startswith(p.path, graph.module .. "/")
			names[#names + 1] = inside and p.path:sub(#graph.module + 2) or p.path
		end

		packages[root] = names
	end

	return packages[root]
end

-- the branches and tags of the repository
local function refs()
	local root = require("wayfinder").module_of()
	if not root then
		return {}
	end

	local out = output({
		"git",
		"-C",
		root,
		"for-each-ref",
		"--format=%(refname:short)",
		"refs/heads",
		"refs/tags",
		"refs/remotes",
	}, 2000)
	return vim.split(out or "", "\n", { trimempty = true })
end

-- what a view takes besides a layout
local targets = {
	pkg = module_packages,
	impact = refs,
	flow = function()
		return { "callers" }
	end,
	refs = function()
		return require("wayfinder.refs").parts
	end,
	peek = function()
		return require("wayfinder").peeks
	end,
}

-- views that open in a place of their own
local no_layout = { peek = true, hover = true, objects = true }

--- The words that can stand at the end of line, a command line up to the
--- cursor, where lead is typed.
---@param lead string
---@param line string
function M.complete(lead, line)
	local wf = require("wayfinder")
	-- the words before the one being typed, without the command itself
	local before = vim.split(vim.trim(line:sub(1, #line - #lead)), "%s+", { trimempty = true })
	table.remove(before, 1)

	local words = {}
	if #before == 0 then
		words = wf.views
	else
		local view = before[1]
		local layout, target = false, false
		for i = 2, #before do
			if vim.tbl_contains(wf.layouts, before[i]) then
				layout = true
			else
				target = true
			end
		end

		if targets[view] and not target then
			vim.list_extend(words, targets[view]())
		end

		if not no_layout[view] and not layout then
			vim.list_extend(words, wf.layouts)
		end
	end

	return vim.tbl_filter(function(w)
		return vim.startswith(w, lead)
	end, words)
end

return M
