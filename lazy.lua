-- lazy.nvim reads this spec from the plugin's root, so `"shrukan/wayfinder"`
-- alone brings its dependency and builds the binary, where there is a Go to
-- build it with: the views from a language server do without. It loads at startup:
-- plugin/ only defines :Wayfinder, the rest loads when it is used, and
-- loaded, :checkhealth wayfinder and :help wayfinder are there from the start.
return {
	"shrukan/wayfinder",
	dependencies = { "MunifTanjim/nui.nvim" },
	build = vim.fn.executable("go") == 1 and "go install ./cmd/wayfinder-go" or function()
		coroutine.yield({
			msg = "no go on PATH: wayfinder-go is not built, and the Go views are not available",
			level = vim.log.levels.INFO,
		})
	end,
	lazy = false,
	opts = {},
}
