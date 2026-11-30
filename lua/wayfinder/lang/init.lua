-- What wayfinder knows about a language beyond what its language server
-- says. Peek, hover and refs work for any language from the server alone;
-- a language with a file here adds to them. Each hook is optional:
--
--   match(file)                   whether the file is the language's
--   root(file)                    the project the file belongs to
--   group(file, root)             what files gather under in refs (Go: the
--                                 package): a label, or nil for none
--   enclosing(read, file, line)   the function line is in:
--                                 {name, line, col} of its name, or nil
--   is_test(file)                 tests come last and are marked
--   facts(locs, root, cb)         what is known of the declarations at
--                                 locs: cb(facts), facts[i] a list of
--                                 badges for locs[i]
--   analyzed                      whether wayfinder-go reads its functions
--                                 (signatures, objects, doc comments)
--   callable                      whether a function found by enclosing
--                                 opens into its calls and callers in the
--                                 viewer (its server's call hierarchy)
local M = {}

M.languages = { require("wayfinder.lang.go") }

-- what a language without a file here has
local defaults = {
	root = function(file)
		return vim.fs.root(file, ".git")
	end,
	group = function()
		return nil
	end,
	enclosing = function()
		return nil
	end,
	is_test = function()
		return false
	end,
	facts = function(_, _, cb)
		vim.schedule(function()
			cb({})
		end)
	end,
	analyzed = false,
	callable = false,
}

--- The language of file, its hooks filled with the defaults.
function M.of(file)
	for _, lang in ipairs(M.languages) do
		if lang.match(file) then
			return setmetatable(lang, { __index = defaults })
		end
	end

	return setmetatable({}, { __index = defaults })
end

return M
