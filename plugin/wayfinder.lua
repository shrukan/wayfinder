if vim.g.loaded_wayfinder then
	return
end

vim.g.loaded_wayfinder = true

-- :help wayfinder needs doc/tags, which plugin managers build on install;
-- a checkout used in place (lazy.nvim's dev, a clone in pack/) has none, so
-- it is built once here
local doc = vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))), "doc")
if vim.fn.filereadable(doc .. "/tags") == 0 and vim.fn.isdirectory(doc) == 1 then
	pcall(vim.cmd.helptags, vim.fn.fnameescape(doc))
end

-- client:request() and friends: older Neovims would fail in the middle of
-- a view, so the command only says what is needed
if vim.fn.has("nvim-0.11") == 0 then
	vim.api.nvim_create_user_command("Wayfinder", function()
		vim.notify("wayfinder needs Neovim 0.11 or newer", vim.log.levels.ERROR)
	end, { nargs = "*" })
	return
end

-- :Wayfinder [view] [layout] [package], e.g. `:Wayfinder cmds float` or
-- `:Wayfinder pkg internal/store`
vim.api.nvim_create_user_command("Wayfinder", function(o)
	local wf = require("wayfinder")
	local opts = {}
	for _, arg in ipairs(vim.list_slice(o.fargs, 2)) do
		if vim.tbl_contains(wf.layouts, arg) then
			opts.layout = arg
		else
			opts.target = arg
		end
	end

	wf.run(o.fargs[1], opts)
end, {
	nargs = "*",
	complete = function(_, line)
		local fs = require("wayfinder")
		local n = #vim.split(vim.trim(line), "%s+") - (line:match("%s$") and 0 or 1)
		if n <= 1 then
			return fs.views
		end

		local view = vim.split(vim.trim(line), "%s+")[2]
		if view == "peek" then
			return fs.peeks
		end

		if view == "flow" then
			return vim.list_extend({ "callers" }, fs.layouts)
		end

		if view == "refs" then
			return vim.list_extend(vim.deepcopy(require("wayfinder.refs").parts), fs.layouts)
		end

		return fs.layouts
	end,
	desc = "Open a wayfinder view of the current Go module: :Wayfinder [cmds|pkg] [current|split|float] [package], :Wayfinder peek [type], :Wayfinder refs [part]",
})
