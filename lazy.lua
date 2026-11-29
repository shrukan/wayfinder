-- lazy.nvim reads this spec from the plugin's root, so `"shrukan/wayfinder"`
-- alone brings its dependency and builds the binary. It loads at startup:
-- plugin/ only defines :Wayfinder, the rest loads when it is used, and
-- loaded, :checkhealth wayfinder and :help wayfinder are there from the start.
return {
	"shrukan/wayfinder",
	dependencies = { "MunifTanjim/nui.nvim" },
	build = "go install ./cmd/wayfinder-go",
	lazy = false,
	opts = {},
}
