-- The keys of wayfinder's windows: the defaults, the user's overrides, and
-- the help and hints that name them. Keys are set per window and action;
-- an action takes a key, a list of keys, or false (no key at all).
local M = {}

M.defaults = {
	-- the tree, in every layout
	tree = {
		activate = "<CR>", -- open or close; on a leaf, go into the code
		toggle = { "o", "<Tab>" },
		expand = "l",
		collapse = "h", -- or up to the parent
		expand_all = "L",
		collapse_all = "H",
		parent = "-",
		jump = "gd", -- into the code of the entry
		open = "go", -- open the code for real (a float closes)
		preview = "p", -- float: hide or show the right pane; else preview
		focus_code = "<wincmd-l>", -- float only
		mode = "O", -- float only: code, objects above the code, objects
		package = "gp",
		back = "<C-o>",
		callers = "gr",
		test = "t", -- impact only: run the tests the changes reach
		diff = "d", -- impact only: show or hide what changed in the code
		info = "K",
		search = "/",
		details = "D",
		help = { "?", "g?" },
		close = "q",
	},
	-- the code pane of the float: set on the file's buffer while it has the
	-- focus, removed after
	code = {
		tree = { "q", "<wincmd-h>" },
		objects = "<wincmd-k>",
		open = "go",
		help = "g?",
	},
	-- the objects pane of the float
	objects = {
		activate = { "<CR>", "o", "<Tab>" },
		tree = { "q", "<wincmd-h>" },
		code = "<wincmd-j>",
		mode = "O",
		help = "g?",
	},
	-- the objects sidebar
	sidebar = {
		activate = { "<CR>", "o", "<Tab>" },
		close = "q",
	},
	-- the peek: set on the peeked file's buffer while the float shows it
	peek = {
		close = "q", -- back to the definition before, or close
		open = "go",
		-- as pickers have them (Telescope, fzf-lua); Vim's own window keys
		-- too, which would fail in a float
		vsplit = { "<C-v>", "<C-w>v", "<C-w><C-v>" },
		split = { "<C-x>", "<C-w>s", "<C-w><C-s>" },
		tab = "<C-t>",
		next = "<C-n>", -- where there are several definitions
		prev = "<C-p>",
	},
	-- the hover: close works from the code too while it is shown; the rest
	-- once you are in it (the hover again goes into it)
	hover = {
		close = "q",
		link = "gx", -- the link under the cursor, else the doc's (pkg.go.dev)
	},
}

--- The defaults with the user's keys over them, action by action: a user's
--- list replaces the default list, it is not merged into it.
function M.merge(defaults, user)
	local out = vim.deepcopy(defaults)
	for window, actions in pairs(user or {}) do
		out[window] = out[window] or {}
		for action, spec in pairs(actions) do
			out[window][action] = spec
		end
	end

	return out
end

-- Floats are out of reach of Vim's window commands, so the panes move
-- between themselves on the keys that move between windows: <C-w>h and
-- <C-w><C-h>, and the user's own mappings that do it (<C-h> mapped to
-- <C-w><C-h>, or to :wincmd h). A mapping to a Lua function cannot be read;
-- such keys go into the config by name.
local function moves_to(rhs)
	-- <C-j> and <C-h> are the same keys as <NL> and <BS>, and Neovim
	-- reports them so
	rhs = (rhs or ""):lower():gsub("%s+", " "):gsub("<nl>", "<c-j>"):gsub("<bs>", "<c-h>")
	return rhs:match("^<c%-w><c%-([hjkl])>$")
		or rhs:match("^<c%-w>([hjkl])$")
		or rhs:match("^<cmd>%s*wincmd ([hjkl])%s*<cr>$")
		or rhs:match("^:%s*wincmd ([hjkl])%s*<cr>$")
end

--- The keys that move to the window in direction dir (h, j, k or l): the
--- user's own first, as the help and hints show the first ones.
function M.window_keys(dir)
	local out = {}
	for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
		if moves_to(m.rhs) == dir and not vim.tbl_contains(out, m.lhs) then
			out[#out + 1] = m.lhs
		end
	end

	for _, k in ipairs({ "<C-w>" .. dir, "<C-w><C-" .. dir .. ">" }) do
		if not vim.tbl_contains(out, k) then
			out[#out + 1] = k
		end
	end

	return out
end

--- The keys a spec names: none for false or nil; "<wincmd-l>" (h, j, k)
--- stands for the keys that move to that window.
function M.list(spec)
	if not spec then
		return {}
	end

	if type(spec) == "string" then
		spec = { spec }
	end

	local out = {}
	for _, key in ipairs(spec) do
		local dir = key:match("^<wincmd%-([hjkl])>$")
		for _, k in ipairs(dir and M.window_keys(dir) or { key }) do
			if not vim.tbl_contains(out, k) then
				out[#out + 1] = k
			end
		end
	end

	return out
end

-- what each action does, as which-key and :map show it
M.descriptions = {
	tree = {
		activate = "open / close, or go into the code",
		toggle = "open / close",
		expand = "expand",
		collapse = "collapse, or up to the parent",
		expand_all = "expand all below",
		collapse_all = "collapse all",
		parent = "up to the parent entry",
		jump = "go into the code",
		open = "open the code for real",
		preview = "right pane / preview",
		focus_code = "into the code pane",
		mode = "right pane: code / objects",
		package = "the package of this entry",
		back = "back to the view before",
		callers = "who calls this function",
		test = "run the tests these changes reach",
		diff = "show / hide what changed",
		info = "the full entry",
		search = "find any entry",
		details = "full / compact lines",
		help = "keys",
		close = "close",
	},
	code = {
		tree = "back to the tree",
		objects = "up to the objects",
		open = "open the file for real",
		help = "keys",
	},
	objects = {
		activate = "definition / open group",
		tree = "back to the tree",
		code = "down to the code",
		mode = "back to the code",
		help = "keys",
	},
	sidebar = {
		activate = "definition / open group",
		close = "close",
	},
	peek = {
		close = "back, or close the peek",
		open = "open the file here",
		vsplit = "open in a split on the right",
		split = "open in a split below",
		tab = "open in a tab",
		next = "next definition",
		prev = "previous definition",
	},
	hover = {
		close = "close",
		link = "open the link",
	},
}

--- The description of an action. The keys live in wayfinder's own windows
--- only, so it needs no prefix to say whose they are.
function M.desc(window, action)
	return (M.descriptions[window] or {})[action]
end

local function config(window)
	local ok, wf = pcall(require, "wayfinder")
	local keys = ok and wf.config and wf.config.keys or M.defaults
	return keys[window] or {}
end

--- The keys of an action, as configured now.
function M.of(window, action)
	return M.list(config(window)[action])
end

--- key → {fn, desc} for a window's actions, for the actions that have keys.
---@param actions table<string, function> action name → what it does
function M.map(window, actions)
	local out = {}
	for action, fn in pairs(actions) do
		for _, key in ipairs(M.of(window, action)) do
			out[key] = { fn, M.desc(window, action) }
		end
	end

	return out
end

--- Sets a window's actions on buf, each with its description.
function M.bind(buf, window, actions)
	for key, m in pairs(M.map(window, actions)) do
		vim.keymap.set("n", key, m[1], { buffer = buf, nowait = true, silent = true, desc = m[2] })
	end
end

-- how a few keys read in a column: the first ones, as they are typed
local function label(keys)
	local shown = {}
	for i = 1, math.min(#keys, 2) do
		shown[i] = keys[i]
	end

	return table.concat(shown, " ")
end

--- Help text for a window, built from its keys as they are now: lines and
--- the marks that colour them ({row, start, end, group}, 0-based). An entry
--- is a line of prose, or {action, text, more text…}; an action without
--- keys is left out.
function M.help(window, entries)
	local width = 11
	local lines, marks = {}, {}
	for _, e in ipairs(entries) do
		if type(e) == "string" then
			lines[#lines + 1] = e
			if e ~= "" then
				marks[#marks + 1] = { #lines - 1, 0, #e, "WayfinderDetail" }
			end
		else
			local keys = M.of(window, e[1])
			if #keys > 0 then
				local l = label(keys)
				local first = 2
				if #l < width then
					lines[#lines + 1] = l .. string.rep(" ", width - #l) .. e[2]
				else
					lines[#lines + 1] = l
					first = 2
					lines[#lines + 1] = string.rep(" ", width) .. e[2]
				end

				marks[#marks + 1] = {
					#lines - (#l < width and 1 or 2),
					0,
					#l,
					"WayfinderKey",
				}
				for i = first + 1, #e do
					lines[#lines + 1] = string.rep(" ", width) .. e[i]
				end
			end
		end
	end

	return lines, marks
end

--- A border hint, " q tree · go open ", from {action, what} pairs; an
--- action without keys is left out.
function M.hint(window, parts)
	local out = {}
	for _, p in ipairs(parts) do
		local keys = M.of(window, p[1])
		if #keys > 0 then
			out[#out + 1] = keys[1] .. " " .. p[2]
		end
	end

	return #out > 0 and (" " .. table.concat(out, " · ") .. " ") or ""
end

return M
