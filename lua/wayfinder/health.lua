-- :checkhealth wayfinder: what it needs, and what makes it better.
local M = {}

function M.check()
	local health = vim.health
	local wf = require("wayfinder")

	health.start("wayfinder: required")
	if vim.fn.has("nvim-0.11") == 1 then
		local v = vim.version()
		health.ok(("Neovim %d.%d.%d"):format(v.major, v.minor, v.patch))
	else
		health.error("Neovim 0.11 or newer is needed", { "update Neovim" })
	end

	if pcall(require, "nui.tree") then
		health.ok("nui.nvim")
	else
		health.error("nui.nvim is missing; it draws the tree", { "install MunifTanjim/nui.nvim" })
	end

	health.start("wayfinder: Go (module, pkg, cmds, impact, objects)")
	-- wayfinder-go is built with the go command and reads the module with it
	if vim.fn.executable("go") == 1 then
		local out = vim.system({ "go", "version" }, { text = true }):wait(5000)
		health.ok(vim.trim(out.stdout or "go"))
	else
		health.info("the go command is not on PATH: no Go views; peek, hover, refs and flow work without it")
	end

	local missing = wf.missing()
	local v, err = wf.bin_version()
	if missing == "bin" then
		health.warn(err)
	elseif missing == "go" and not v then
		health.info("wayfinder-go is not used without go")
	elseif not v then
		health.error(err)
	elseif v.protocol ~= wf.protocol then
		health.error(
			("%s %s speaks protocol %d, this plugin %d"):format(wf.config.bin, v.version, v.protocol, wf.protocol),
			{ "reinstall it with `" .. wf.install .. "`, or update the plugin" }
		)
	else
		health.ok(("%s %s (protocol %d)"):format(vim.fn.exepath(wf.config.bin), v.version, v.protocol))
	end

	health.start("wayfinder: optional")
	if vim.fn.executable("gopls") == 1 then
		health.ok("gopls: Go's calls, callers, implementations and flow (it must be running for the module)")
	elseif missing == "go" then
		health.info("gopls not found; it is for Go code")
	else
		health.warn("gopls not found: no call tree, callers, implementations or flow for Go")
	end

	if pcall(require, "telescope.pickers") then
		health.ok("telescope.nvim: / and the package picker with a preview")
	else
		health.info("telescope.nvim not found: / and the package picker use vim.ui.select")
	end

	local has_go = pcall(vim.treesitter.get_string_parser, "package x", "go")
		and pcall(vim.treesitter.query.get, "go", "highlights")
	if has_go then
		health.ok("Go treesitter grammar: objects and signatures in your colorscheme's Go colours")
	else
		health.info("no Go treesitter grammar: objects and signatures use wayfinder's own colours")
	end

	if pcall(require, "which-key") then
		health.ok("which-key.nvim: lists the keys of each window")
	else
		health.info("which-key.nvim not found: ? and g? list the keys")
	end

	-- the terminal's font cannot be seen from here
	health.info("icons need a Nerd Font in the terminal (not checkable from Neovim)")
end

return M
