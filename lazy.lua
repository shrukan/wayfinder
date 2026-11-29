-- lazy.nvim reads this spec from the plugin's root, so `"shrukan/wayfinder"`
-- alone brings its dependency, builds the binary and loads on the command.
return {
	"shrukan/wayfinder",
	dependencies = { "MunifTanjim/nui.nvim" },
	build = "go install ./cmd/wayfinder-go",
	cmd = "Wayfinder",
	opts = {},
}
