if vim.g.loaded_wayfinder then
	return
end
vim.g.loaded_wayfinder = true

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
		return n <= 1 and fs.views or fs.layouts
	end,
	desc = "Open a wayfinder view of the current Go module: :Wayfinder [cmds|pkg] [current|split|float] [package]",
})
