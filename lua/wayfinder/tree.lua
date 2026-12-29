-- The one tree viewer every wayfinder view uses: it renders the CLI's tree
-- document (label, kind, detail, badges, loc, children) with nui.nvim.
local Layout = require("nui.layout")
local NuiLine = require("nui.line")
local NuiTree = require("nui.tree")
local Popup = require("nui.popup")
local godoc = require("wayfinder.godoc")
local Split = require("nui.split")

local keys = require("wayfinder.keys")

local M = {}

M.icons = {
	command = "󰆍",
	handler = "󰊕",
	call = "󰊕",
	impl = "󰆧",
	outside = "…",
	-- by code point, so they cannot get lost (nf-fa-flag, nf-fa-tag)
	flags = vim.fn.nr2char(0xF024),
	flag = vim.fn.nr2char(0xF02B),
	-- a function's objects (nf-fa-cubes, list, sign_in, sign_out, circle_o,
	-- cube, cog, dot_circle, bolt)
	objects = vim.fn.nr2char(0xF1B3),
	group = vim.fn.nr2char(0xF03A),
	param = vim.fn.nr2char(0xF090),
	result = vim.fn.nr2char(0xF08B),
	["local"] = vim.fn.nr2char(0xF10C),
	type = vim.fn.nr2char(0xF1B2),
	var = vim.fn.nr2char(0xF013),
	const = vim.fn.nr2char(0xF192),
	funcval = vim.fn.nr2char(0xF0E7),
	field = vim.fn.nr2char(0xF0C9), -- nf-fa-bars
	unresolved = "",
	cycle = "󰑓",
	-- the package view (nf-oct-package, nf-md-function, nf-md-function_variant)
	package = vim.fn.nr2char(0xF487),
	func = vim.fn.nr2char(0xF0295),
	method = vim.fn.nr2char(0xF0871),
	impls = "󰆧",
	callers = vim.fn.nr2char(0xF03A),
	-- the entry in full, in the right pane: no icons, it is prose
	about = " ",
	badge = " ",
	doc = " ",
	dir = vim.fn.nr2char(0xF07B), -- nf-fa-folder
	-- how a package works: its files, the places others use it, a function
	-- the call tree has laid out above already (nf-fa-file, nf-fa-level_down)
	file = vim.fn.nr2char(0xF15B),
	site = vim.fn.nr2char(0xF149),
	seen = "↑",
	-- after a run of the tests (impact)
	failures = "✗",
	failure = "✗",
	-- changed functions without a test (nf-fa-warning, nf-fa-info_circle)
	warnings = vim.fn.nr2char(0xF071),
	info = vim.fn.nr2char(0xF05A),
}

-- default = true: a colorscheme or the user can override any of these
local links = {
	WayfinderHandler = "Identifier",
	WayfinderPackage = "Include",
	WayfinderFunc = "Function",
	WayfinderMethod = "Function",
	WayfinderImpls = "Type",
	WayfinderCallers = "Special",
	WayfinderAbout = "Title",
	WayfinderDir = "Directory",
	WayfinderFile = "Directory",
	WayfinderSite = "Identifier",
	WayfinderSeen = "Comment",
	WayfinderCall = "Identifier",
	WayfinderImpl = "Type",
	WayfinderOutside = "Comment",
	WayfinderFlags = "Special",
	WayfinderFlag = "Constant",
	WayfinderKey = "Special",
	WayfinderField = "Identifier",
	WayfinderDoc = "Comment",
	WayfinderSig = "Type",
	WayfinderObjects = "Special",
	WayfinderGroup = "Special",
	WayfinderParam = "Identifier",
	WayfinderResult = "Identifier",
	WayfinderLocal = "Identifier",
	WayfinderType = "Type",
	WayfinderVar = "Identifier",
	WayfinderConst = "Constant",
	WayfinderFuncval = "Function",
	WayfinderEnv = "String",
	WayfinderLoading = "Comment",
	WayfinderUnresolved = "DiagnosticWarn",
	WayfinderFailures = "DiagnosticError",
	WayfinderFailure = "DiagnosticError",
	WayfinderWarnings = "DiagnosticWarn",
	WayfinderInfo = "DiagnosticInfo",
	WayfinderCycle = "DiagnosticHint",
	WayfinderDetail = "Comment",
	WayfinderBadge = "DiagnosticInfo",
	WayfinderExpander = "NonText",
	WayfinderGuide = "NonText",
	WayfinderWhere = "NonText",
	WayfinderPath = "Title",
	WayfinderDiffNew = "DiffAdd",
	WayfinderDiffOld = "DiffDelete",
	WayfinderHoverCode = "@markup.raw",
	WayfinderHoverLink = "@markup.link",
	-- many colorschemes give CursorLine the float background, which hides the
	-- cursor line in a float; Visual stands out from both
	WayfinderCursorLine = "Visual",
}
local function set_highlights()
	for group, target in pairs(links) do
		vim.api.nvim_set_hl(0, group, { link = target, default = true })
	end

	-- a command's name is what the tree is about: the colorscheme's function
	-- colour, in bold (a link cannot add bold, so it is copied)
	local fn = vim.api.nvim_get_hl(0, { name = "Function", link = false })
	vim.api.nvim_set_hl(0, "WayfinderCommand", { fg = fn.fg, ctermfg = fn.ctermfg, bold = true, default = true })
	-- the borders between the panes: FloatBorder, unless the colorscheme
	-- draws it in the float's own background (jellybeans does), which hides
	-- where one pane ends; then the colour of comments
	local float = vim.api.nvim_get_hl(0, { name = "NormalFloat", link = false })
	local border = vim.api.nvim_get_hl(0, { name = "FloatBorder", link = false })
	if border.fg and border.fg ~= float.bg and border.fg ~= border.bg then
		vim.api.nvim_set_hl(0, "WayfinderBorder", { link = "FloatBorder", default = true })
	else
		local comment = vim.api.nvim_get_hl(0, { name = "Comment", link = false })
		vim.api.nvim_set_hl(0, "WayfinderBorder", {
			fg = comment.fg,
			ctermfg = comment.ctermfg,
			bg = border.bg or float.bg,
			default = true,
		})
	end
end

set_highlights()
vim.api.nvim_create_autocmd("ColorScheme", {
	group = vim.api.nvim_create_augroup("wayfinder_highlights", { clear = true }),
	callback = set_highlights,
})

-- every float's border, so the panes stay apart in any colorscheme
local border_hl = "FloatBorder:WayfinderBorder"

local function kind_hl(kind)
	return "Wayfinder" .. kind:sub(1, 1):upper() .. kind:sub(2)
end

-- the help of each window: prose, and {action, text…} that keys.help
-- turns into lines with the keys as they are configured
local help = {
	float = {
		"The code pane follows the cursor.",
		"",
		{
			"activate",
			"toggle an entry with children;",
			"on a leaf, go into the code",
			"(a handler opens into what it calls,",
			"an interface method into its",
			"implementations, from the language",
			"server)",
		},
		{ "jump", "go into the code of any entry" },
		{ "focus_code", "go into the code (back from there:", "q or <C-h>)" },
		{ "open", "open the code for real and close" },
		{
			"mode",
			"right pane: the code, the objects of",
			"the function under the cursor above",
			"the code (a tall float), or the",
			"objects alone",
		},
		{ "preview", "hide / show the right pane" },
		{ "toggle", "toggle" },
		{ "expand", "expand" },
		{ "collapse", "collapse or go to parent" },
		{ "expand_all", "expand all below" },
		{ "collapse_all", "collapse all" },
		{ "package", "the package of the entry, in its view" },
		{ "back", "back to the view before" },
		{ "callers", "who calls the function (language server)" },
		{ "test", "impact: run the tests the changes reach" },
		{ "diff", "impact: show / hide what changed in the code" },
		{ "parent", "up to the entry it belongs to" },
		{ "info", "show the full entry" },
		{ "details", "details: full / compact lines" },
		{ "search", "find any entry, collapsed ones too" },
		{ "help", "these keys" },
		{ "close", "close" },
		"",
		"×n on a call: how many places call it",
	},
	code = {
		"An ordinary buffer: read, search, use LSP, edit.",
		"",
		{ "tree", "back to the tree" },
		{ "objects", "up to the objects, when they are", "above the code" },
		{ "open", "open the file for real here and close" },
		{ "help", "these keys" },
	},
	objects = {
		"What the function works with, by kind.",
		"",
		{
			"activate",
			"an object's definition: in the code",
			"below, or the pane turns to code;",
			"on a group, open / close it",
		},
		{ "code", "down to the code below" },
		{ "tree", "back to the tree" },
		{ "mode", "back to the code" },
		{ "help", "these keys" },
		"",
		"(n)        entries in the group",
		"used ×n    times the name appears in the",
		"           function, signature included",
		"read ×n    reads / writes of a field",
		"write ×n",
	},
	window = {
		{ "activate", "toggle an entry with children;", "on a leaf, jump to the code" },
		{ "jump", "jump to the code of any entry", "(<C-o> comes back)" },
		{ "open", "the same" },
		{ "preview", "preview the code, stay in the tree" },
		{ "toggle", "toggle" },
		{ "expand", "expand" },
		{ "collapse", "collapse or go to parent" },
		{ "expand_all", "expand all below" },
		{ "collapse_all", "collapse all" },
		{ "package", "the package of the entry, in its view" },
		{ "back", "back to the view before" },
		{ "callers", "who calls the function (language server)" },
		{ "test", "impact: run the tests the changes reach" },
		{ "diff", "impact: show / hide what changed in the code" },
		{ "parent", "up to the entry it belongs to" },
		{ "info", "show the full entry" },
		{ "details", "details: full / compact lines" },
		{ "search", "find any entry, collapsed ones too" },
		{ "help", "these keys" },
		{ "close", "close" },
	},
}

-- entries whose children are loaded from gopls when first expanded: what a
-- handler or a call calls, and an interface method's implementations
local function is_lazy(item)
	return item.lazy
		-- a package or the commands, filled in by the CLI when opened
		or item.expand ~= nil
		or item.kind == "handler"
		-- the package view: a function's calls, an interface's implementations
		or item.kind == "func"
		or item.kind == "method"
		or item.interface
end

local function build(items, ids)
	local out = {}
	for _, item in ipairs(items or {}) do
		ids.n = ids.n + 1
		local id = tostring(ids.n)
		-- the package of the nearest command above, so a command's own shows
		-- only where it differs
		local outer = ids.pkg
		ids.pkg = item.pkg or outer
		local children = build(item.children, ids)
		ids.pkg = outer
		local lazy = is_lazy(item) and #children == 0
		-- a leaf must get no table at all: nui treats any children table,
		-- even an empty one, as something to expand; a lazy entry gets an
		-- empty one on purpose, filled when it is first expanded
		local kids = #children > 0 and children or (lazy and {} or nil)
		out[#out + 1] = NuiTree.Node({ id = id, item = item, lazy = lazy, parent_pkg = ids.pkg }, kids)
	end

	return out
end

-- the expander arrows, by code point: a glyph typed into the source is too
-- easily lost (nf-oct-chevron_right and nf-oct-chevron_down)
M.expander = { closed = vim.fn.nr2char(0xF460), open = vim.fn.nr2char(0xF47C) }

-- whether an entry can be expanded: it has children, or may have once loaded
local function expandable(node)
	return #node:get_child_ids() > 0 or (node.lazy and not node.loaded)
end

-- functions: their godoc says what they are for
local function is_func(item)
	return item.kind == "handler"
		or item.kind == "call"
		or item.kind == "impl"
		or item.kind == "func"
		or item.kind == "method"
end

-- objects with a definition of their own, which may carry godoc
local documented = { type = true, var = true, const = true, field = true, funcval = true }

-- the synopsis of an entry's godoc, read once per entry: the doc comment
-- above its definition or, for a field, constant or variable, the comment
-- at the end of its line
local function synopsis(node)
	if node.synopsis == nil then
		local loc = node.item.loc
		local doc = loc and godoc.doc(loc.file, loc.line) or {}
		if #doc == 0 and loc and documented[node.item.kind] and node.item.kind ~= "funcval" then
			doc = godoc.trailing(loc.file, loc.line)
		end

		node.synopsis = godoc.synopsis(doc) or false
	end

	return node.synopsis or nil
end

-- Go highlighting for a piece of Go shown outside a Go buffer: text is
-- parsed between prefix and suffix, which make it valid Go (a parameter as
-- `func _(text) {}`, a field as `_ = text`), with the grammar's highlight
-- query, so it takes the same colours as in the code. Returns spans
-- {start, end, group} within text, or nil without the Go grammar.
local function parse_go(prefix, text, suffix)
	local source = prefix .. text .. suffix
	local ok, parser = pcall(vim.treesitter.get_string_parser, source, "go")
	if not ok or not parser then
		return nil
	end

	local ok_parse, trees = pcall(parser.parse, parser)
	local ok_query, query = pcall(vim.treesitter.query.get, "go", "highlights")
	if not ok_parse or not ok_query or not query then
		return nil
	end

	local spans = {}
	for id, node in query:iter_captures(trees[1]:root(), source, 0, -1) do
		local sr, sc, er, ec = node:range()
		sc, ec = sc - #prefix, ec - #prefix
		if sr == 0 and er == 0 and sc >= 0 and ec <= #text and ec > sc then
			spans[#spans + 1] = { sc, ec, "@" .. query.captures[id] .. ".go" }
		end
	end

	return spans
end

-- text cut into {piece, group} segments by its Go spans, a narrower span
-- over a wider one as in the code; override recolours the last identifier
-- (a constant or a function value, which Go syntax alone cannot tell)
local function go_segments(prefix, text, suffix, fallback, override)
	local spans = parse_go(prefix, text, suffix)
	if not spans then
		return { { text, fallback } }
	end

	table.sort(spans, function(a, b)
		return (a[2] - a[1]) > (b[2] - b[1])
	end)

	local hl = {}
	for _, sp in ipairs(spans) do
		for i = sp[1] + 1, sp[2] do
			hl[i] = sp[3]
		end
	end

	if override then
		local last = text:match("()[%w_]+%)?$")
		if last then
			for i = last, #text do
				if text:sub(i, i):match("[%w_]") then
					hl[i] = override
				end
			end
		end
	end

	local segs, start = {}, 1
	for i = 2, #text + 1 do
		if i > #text or hl[i] ~= hl[start] then
			-- what Go's highlights leave out (spaces) gets no group of its own:
			-- "Normal" would paint a float with the editor's background
			segs[#segs + 1] = { text:sub(start, i - 1), hl[start] }
			start = i
		end
	end

	return segs
end

-- how each kind of object reads as Go: the context its label is parsed in
local go_context = {
	param = { "func _(", ") {}" },
	["local"] = { "var ", "" },
	type = { "var _ ", "" },
	field = { "_ = ", "" },
	var = { "_ = ", "" },
	const = { "_ = ", "", "@constant.go" },
	funcval = { "_ = ", "", "@function.go" },
}

local function append_segments(line, segs)
	for _, seg in ipairs(segs) do
		line:append(seg[1], seg[2])
	end
end

-- one line of the tree. compact leaves out the long parts, signature and
-- description, and keeps the name and the badges, which carry meaning
-- (required, $ENV, interface); K still shows everything.
-- badges that count how much something is used: on nearly every function,
-- type and field, and already what the lists are ranked by, so the tree
-- leaves them to the footer and the markers that stand out stay
local function counts_use(badge)
	return badge:match("^used ×") or badge:match("^read ×") or badge:match("^write ×") or badge == "not used outside"
end

local function render_line(node, compact, bare, quiet)
	local item = node.item
	local line = NuiLine()
	-- one guide per level, so it is plain which entry a call belongs to;
	-- bare (the footer) leaves out where the entry sits
	if not bare and node:get_depth() > 1 then
		line:append(string.rep("│ ", node:get_depth() - 1), "WayfinderGuide")
	end

	if bare then
		line:append(" ")
	elseif expandable(node) then
		local open = node:is_expanded() and #node:get_child_ids() > 0
		line:append((open and M.expander.open or M.expander.closed) .. " ", "WayfinderExpander")
	else
		line:append("  ")
	end

	local hl = kind_hl(item.kind)
	if item.kind == "handler" then
		-- what a command runs, read as part of the command above it
		line:append("→ " .. (M.icons.handler or "") .. " " .. item.label, hl)
	elseif item.kind == "result" or go_context[item.kind] then
		-- an object reads as the Go it is
		line:append((M.icons[item.kind] or "•") .. " ", hl)
		if not node.segs then
			local ctx = go_context[item.kind]
			if item.kind == "result" then
				ctx = item.label:find(" ") and { "func _() (", ") {}" } or { "func _() ", " {}" }
			end

			node.segs = go_segments(ctx[1], item.label, ctx[2], hl, ctx[3])
		end

		append_segments(line, node.segs)
	else
		line:append((M.icons[item.kind] or "•") .. " " .. item.label, hl)
	end

	-- where a command lives: on a root, and where it moves to another
	-- package, unless the package is named as the command is
	if item.pkg and item.pkg ~= node.parent_pkg and item.pkg ~= item.label:match("^%S+") then
		line:append(" · " .. item.pkg, "WayfinderWhere")
	end

	-- a function listed for where it uses something (refs) shows that use,
	-- not its signature
	if item.sig and not compact and not item.use then
		-- the types it takes and returns, to scan a list of calls by, in the
		-- colours they have in the code
		if node.sig_text ~= item.sig then
			node.sig_text = item.sig
			node.sig_segs = go_segments("func _", item.sig, " {}", "WayfinderSig")
		end

		append_segments(line, node.sig_segs)
	end

	for _, badge in ipairs(item.badges or {}) do
		-- where a flag's value may also come from stands out: $ENV
		if not (quiet and counts_use(badge)) then
			local group = badge:sub(1, 1) == "$" and "WayfinderEnv" or "WayfinderBadge"
			line:append(" [" .. badge .. "]", badge == "failed" and "WayfinderFailure" or group)
		end
	end

	if compact then
		-- name and badges only
	elseif item.use and item.detail then
		if item.plain then
			line:append("  " .. item.detail, "WayfinderDetail")
		else
			if not node.detail_segs then
				node.detail_segs = go_segments("func _() { ", item.detail, " }", "WayfinderDetail")
			end

			line:append("  ")
			append_segments(line, node.detail_segs)
		end
	elseif is_func(item) then
		-- for a function: its godoc's first sentence; the package path only
		-- until the signature, which says more, has arrived
		local doc = synopsis(node)
		if doc then
			line:append("  " .. doc, "WayfinderDetail")
		end

		if not item.sig and item.detail and item.detail ~= "" then
			line:append("  · " .. item.detail, "WayfinderWhere")
		end
	elseif item.detail and item.kind == "site" and item.plain then
		-- a line of another language's code: as it is
		line:append("  " .. item.detail, "WayfinderDetail")
	elseif item.detail and item.kind == "site" then
		-- the line of code that uses it, as code
		if not node.detail_segs then
			node.detail_segs = go_segments("func _() { ", item.detail, " }", "WayfinderDetail")
		end

		line:append("  ")
		append_segments(line, node.detail_segs)
	elseif item.detail and (item.kind == "var" or item.kind == "const" or item.kind == "field") then
		if not node.detail_segs then
			node.detail_segs = go_segments("var _ ", item.detail, "", "WayfinderDetail")
		end

		line:append("  ")
		append_segments(line, node.detail_segs)
	elseif item.detail then
		line:append("  " .. item.detail, "WayfinderDetail")
	end

	if not compact and documented[item.kind] then
		local doc = synopsis(node)
		if doc then
			line:append("  " .. doc, "WayfinderDoc")
		end
	end

	if node.loading then
		line:append("  loading…", "WayfinderLoading")
	end

	return line
end

local function prepare(node)
	return render_line(node, false)
end

-- window-local options, set for the tree's buffer only (:setlocal), so the
-- window keeps its own settings for the files opened in it later
local win_opts = {
	number = false,
	relativenumber = false,
	wrap = false,
	cursorline = true,
	signcolumn = "no",
	winhighlight = "CursorLine:WayfinderCursorLine",
}

-- the window and buffer the tree lives in. "current" takes over the window
-- the view was opened from, as netrw or neo-tree's current mode do; "split"
-- opens a sidebar beside that window, never at the editor's edge, so it
-- does not land on the far side of a file explorer; "float" opens a centred
-- floating window that closes once you leave it, as Telescope does.
local function host(opts)
	local name = "wayfinder://" .. opts.title
	local old = vim.fn.bufnr(name)
	if old > 0 then
		vim.api.nvim_buf_delete(old, { force = true })
	end

	local win = opts.source_win
	if not (win and vim.api.nvim_win_is_valid(win)) then
		win = vim.api.nvim_get_current_win()
	end

	local h = {}
	if opts.layout == "float" then
		-- two panes in one float: the tree, and the code of the entry under
		-- the cursor, as Telescope's previewer or lspsaga's peek window show it
		local cfg = vim.tbl_deep_extend("force", {
			size = { width = "90%", height = "85%" },
			tree_width = "45%",
			preview = "auto",
			auto_width = 140,
			objects = "auto",
			objects_height = "35%",
			stack_lines = 40,
		}, opts.float or {})
		local tree_popup = Popup({
			enter = true,
			focusable = true,
			win_options = { winhighlight = border_hl },
			border = {
				style = "rounded",
				-- a cell between the border and the first indent guide, which
				-- would otherwise read as a second border
				padding = { top = 0, bottom = 0, left = 1, right = 0 },
				text = {
					top = " wayfinder: " .. opts.title .. " ",
					top_align = "center",
					bottom = "",
					bottom_align = "center",
				},
			},
		})
		local code_popup = Popup({
			focusable = true,
			win_options = { winhighlight = border_hl },
			border = {
				style = "rounded",
				text = { top = "", top_align = "center", bottom = "", bottom_align = "right" },
			},
		})
		-- the function's objects, above the code, where the float is tall
		-- enough for both
		local objects_popup = Popup({
			focusable = true,
			win_options = { winhighlight = border_hl },
			border = {
				style = "rounded",
				text = { top = "", top_align = "center", bottom = "", bottom_align = "right" },
			},
		})
		-- the entry under the cursor in full, across the whole float, so
		-- what a narrow tree cuts off can still be read
		local footer_popup = cfg.footer ~= false
			and Popup({
				focusable = false,
				win_options = { winhighlight = border_hl, wrap = true, linebreak = true },
				border = { style = "rounded", padding = { 0, 1 } },
			})
		-- the right pane: shown, or hidden so the tree gets the whole width;
		-- "auto" hides it on a narrow screen. Stacked, it holds the objects
		-- above the code. The footer goes below both.
		local function panes(pane, stacked)
			if pane and stacked then
				return {
					Layout.Box(tree_popup, { size = cfg.tree_width }),
					Layout.Box({
						Layout.Box(objects_popup, { size = cfg.objects_height }),
						Layout.Box(code_popup, { grow = 1 }),
					}, { dir = "col", grow = 1 }),
				}
			end

			if pane then
				return {
					Layout.Box(tree_popup, { size = cfg.tree_width }),
					Layout.Box(code_popup, { grow = 1 }),
				}
			end

			return { Layout.Box(tree_popup, { size = "100%" }) }
		end

		local function box(pane, stacked)
			if not footer_popup then
				return Layout.Box(panes(pane, stacked), { dir = "row" })
			end

			return Layout.Box({
				Layout.Box(panes(pane, stacked), { dir = "row", grow = 1 }),
				Layout.Box(footer_popup, { size = (cfg.footer_lines or 2) + 2 }),
			}, { dir = "col" })
		end

		local pane = cfg.preview
		if pane == "auto" or pane == nil then
			pane = vim.o.columns >= (cfg.auto_width or 140)
		end

		-- the float's height in lines, to tell whether both fit
		local height = cfg.size.height or cfg.size
		if type(height) == "string" then
			height = math.floor(vim.o.lines * (tonumber(height:match("^(%d+)%%$")) or 100) / 100)
		end

		h.can_stack = cfg.objects == true
			or (cfg.objects == "auto" and type(height) == "number" and height >= cfg.stack_lines)
		h.stacked = h.can_stack
		local layout = Layout({ relative = "editor", position = "50%", size = cfg.size }, box(pane, h.stacked))
		layout:mount()
		h.bufnr, h.winid = tree_popup.bufnr, tree_popup.winid
		h.code_popup, h.tree_popup, h.objects_popup = code_popup, tree_popup, objects_popup
		h.footer_popup = footer_popup or nil
		h.pane = pane
		-- the code pane's window while it is shown; it is a new one each time
		function h.code_win()
			local w = h.pane and code_popup.winid
			return (w and vim.api.nvim_win_is_valid(w)) and w or nil
		end

		-- the objects' window above the code while both are shown
		function h.objects_win()
			local w = h.pane and h.stacked and objects_popup.winid
			return (w and vim.api.nvim_win_is_valid(w)) and w or nil
		end

		function h.set_pane(on, stacked)
			if stacked == nil then
				stacked = h.stacked
			end

			if on == h.pane and stacked == h.stacked then
				return
			end

			h.pane, h.stacked = on, stacked
			h.toggling = true
			layout:update(box(on, stacked))
			h.toggling = false
			if vim.api.nvim_win_is_valid(h.winid) then
				vim.api.nvim_set_current_win(h.winid)
			end
		end

		vim.bo[h.bufnr].bufhidden = "wipe"
		h.group = vim.api.nvim_create_augroup("wayfinder_float_" .. h.bufnr, { clear = true })
		local closed = false
		function h.close()
			if closed then
				return
			end

			closed = true
			if h.on_close then
				h.on_close()
			end

			pcall(vim.api.nvim_del_augroup_by_id, h.group)
			layout:unmount()
		end

		-- moving between the two panes keeps the float; leaving both closes it
		vim.api.nvim_create_autocmd("WinLeave", {
			group = h.group,
			callback = function()
				vim.schedule(function()
					local cur = vim.api.nvim_get_current_win()
					if
						not closed
						and not h.picking
						and not h.toggling
						and cur ~= h.winid
						and cur ~= h.code_win()
						and cur ~= h.objects_win()
						and cur ~= h.popup_winid
					then
						h.close()
					end
				end)
			end,
		})
	elseif opts.layout == "split" then
		local split = Split(vim.tbl_deep_extend("force", { position = "left", size = 60 }, opts.split or {}, {
			relative = { type = "win", winid = win },
		}))
		split:mount()
		h.bufnr, h.winid = split.bufnr, split.winid
		vim.bo[h.bufnr].bufhidden = "wipe"
		function h.close()
			split:unmount()
		end
	else
		h.bufnr = vim.api.nvim_create_buf(false, true)
		h.winid = win
		-- kept while hidden, so <C-o> after a jump brings the tree back
		vim.bo[h.bufnr].bufhidden = "hide"
		local back = vim.api.nvim_win_get_buf(win)
		vim.api.nvim_win_set_buf(win, h.bufnr)
		function h.close()
			if vim.api.nvim_win_get_buf(h.winid) == h.bufnr and vim.api.nvim_buf_is_valid(back) then
				vim.api.nvim_win_set_buf(h.winid, back)
			end

			if vim.api.nvim_buf_is_valid(h.bufnr) then
				vim.api.nvim_buf_delete(h.bufnr, { force = true })
			end
		end
	end

	vim.api.nvim_set_current_win(h.winid)
	vim.bo[h.bufnr].filetype = "wayfinder"
	pcall(vim.api.nvim_buf_set_name, h.bufnr, name)
	for k, val in pairs(win_opts) do
		vim.wo[h.winid][0][k] = val
	end

	-- answers that arrive after closing (the CLI, gopls) must not touch it
	local close, closed = h.close, false
	function h.close()
		if not closed then
			closed = true
			close()
		end
	end

	function h.is_closed()
		return closed
	end

	return h
end

-- shows lines in a small float over the tree, for help and entry details;
-- q, <Esc> or the key that opened it close it and return to the tree
local popup_ns = vim.api.nvim_create_namespace("wayfinder_popup")

-- spans of Go highlighting for a declaration, for K
local function go_spans(text)
	return parse_go("", text, " {}")
end

---@param marks? table[] {row, start_col, end_col, hl_group}, 0-based
local function popup(h, title, lines, keys, marks)
	local width = 0
	for _, l in ipairs(lines) do
		width = math.max(width, vim.fn.strdisplaywidth(l))
	end

	local back = vim.api.nvim_get_current_win()
	local p = Popup({
		enter = true,
		focusable = true,
		relative = "editor",
		position = "50%",
		size = { width = math.min(width + 2, vim.o.columns - 4), height = math.min(#lines, vim.o.lines - 4) },
		zindex = 60,
		border = { style = "rounded", padding = { 0, 1 }, text = { top = " " .. title .. " ", top_align = "center" } },
		buf_options = { bufhidden = "wipe" },
		win_options = { wrap = true, cursorline = false, winhighlight = border_hl },
	})
	p:mount()
	vim.api.nvim_buf_set_lines(p.bufnr, 0, -1, false, lines)
	for _, m in ipairs(marks or {}) do
		pcall(vim.api.nvim_buf_set_extmark, p.bufnr, popup_ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
	end

	vim.bo[p.bufnr].modifiable = false
	h.popup_winid = p.winid

	local done = false
	local function close()
		if done then
			return
		end

		done = true
		h.popup_winid = nil
		p:unmount()
		if vim.api.nvim_win_is_valid(back) then
			vim.api.nvim_set_current_win(back)
		end
	end

	for _, key in ipairs(vim.list_extend({ "q", "<Esc>" }, keys or {})) do
		p:map("n", key, close, { noremap = true, nowait = true })
	end

	-- leaving it any other way closes it too
	p:on("WinLeave", function()
		vim.schedule(function()
			if not done then
				done = true
				h.popup_winid = nil
				p:unmount()
			end
		end)
	end)

	return p
end

-- reports whether another Neovim has file open: a swap file for it, in
-- one of 'directory''s places and named the way Neovim names them, that
-- belongs to another process
local function held_elsewhere(file)
	local full = vim.fn.fnamemodify(file, ":p")
	for _, dir in ipairs(vim.split(vim.o.directory, ",", { trimempty = true })) do
		local base
		if dir:match("//$") then
			-- a trailing // means: the full path, with % for each /
			base = vim.fn.expand((dir:gsub("/+$", ""))) .. "/" .. (full:gsub("/", "%%"))
		else
			local d = dir == "." and vim.fn.fnamemodify(full, ":h") or vim.fn.expand((dir:gsub("/+$", "")))
			base = d .. "/." .. vim.fn.fnamemodify(full, ":t")
		end

		for _, swap in ipairs(vim.fn.glob(vim.fn.escape(base, "[]*?") .. ".sw?", false, true)) do
			local info = vim.fn.swapinfo(swap)
			if info.pid and info.pid ~= 0 and info.pid ~= vim.fn.getpid() then
				return true
			end
		end
	end

	return false
end

--- Opens doc as a tree.
---@param doc table a wayfinder tree document
---@param opts { title: string, layout?: "current"|"split"|"float", expand?: integer, root?: string, module?: string, source_win?: integer, split?: table, float?: table }
---@return table viewer with bufnr, winid, tree and the actions the keys run
function M.open(doc, opts)
	local h = host(opts)
	godoc.reset()
	require("wayfinder.funcs").reset()
	-- details: full or compact lines; "auto" is compact when the tree is too
	-- narrow for signatures and descriptions to be read
	local compact = opts.details == "compact"
	if opts.details == "auto" or opts.details == nil then
		compact = vim.api.nvim_win_get_width(h.winid) < (opts.details_width or 70)
	end

	local ids = { n = 0 }
	local tree = NuiTree({
		bufnr = h.bufnr,
		nodes = build(doc.roots, ids),
		prepare_node = function(node)
			return render_line(node, compact, false, true)
		end,
		get_node_id = function(node)
			return node.id
		end,
	})
	-- open the first opts.expand levels; 0 starts with everything collapsed
	local function expand_to(nodes, depth)
		if depth <= 0 then
			return
		end

		for _, node in ipairs(nodes) do
			node:expand()
			expand_to(tree:get_nodes(node:get_id()), depth - 1)
		end
	end

	expand_to(tree:get_nodes(), opts.expand or 0)
	tree:render()

	local v = {
		bufnr = h.bufnr,
		tree = tree,
		close = h.close,
		is_closed = h.is_closed,
		code_win = h.code_win,
		objects_win = h.objects_win,
		-- the right pane: "code", "both" (objects above the code) or "objects"
		mode = h.stacked and "both" or "code",
	}

	-- D: full or compact lines
	function v.toggle_details()
		compact = not compact
		tree:render()
	end

	function v.compact()
		return compact
	end

	local funcs = require("wayfinder.funcs")
	local fctx = { bin = opts.bin or "wayfinder-go", root = opts.root }
	local float = h.code_win ~= nil

	-- where the entry under the cursor sits: the command path as typed on
	-- the command line, then the calls that lead to it,
	-- `tool › db › migrate → sub.run → (*runner).migrate`
	function v.path(node)
		node = node or tree:get_node()
		local cmds, calls, flag = {}, {}, nil
		while node do
			local item = node.item
			if item.kind == "command" or item.kind == "cycle" then
				table.insert(cmds, 1, (item.label:gsub(" %(.*%)$", "")))
			elseif item.kind == "handler" or item.kind == "call" or item.kind == "impl" then
				table.insert(calls, 1, (item.label:gsub("^func literal → ", "")))
			elseif item.kind == "flag" then
				flag = item.label:match("^[^,]+")
			end

			local parent = node:get_parent_id()
			node = parent and tree:get_node(parent) or nil
		end

		-- commands, then the calls down to the entry, then the flag or object
		-- it is: the order they nest in
		local path = table.concat(cmds, " › ")
		if #calls > 0 then
			path = path .. (path ~= "" and " → " or "") .. table.concat(calls, " → ")
		end

		if flag then
			path = path .. " " .. flag
		end

		return path
	end

	-- shown where the eye is: the float's bottom border, else the winbar
	-- the footer: the entry under the cursor with everything it has
	local footer_ns = vim.api.nvim_create_namespace("wayfinder_footer")
	local function show_footer()
		local fp = h.footer_popup
		if not (fp and fp.bufnr and vim.api.nvim_buf_is_valid(fp.bufnr)) then
			return
		end

		local node = tree:get_node()
		vim.bo[fp.bufnr].modifiable = true
		vim.api.nvim_buf_set_lines(fp.bufnr, 0, -1, false, { "" })
		vim.api.nvim_buf_clear_namespace(fp.bufnr, footer_ns, 0, -1)
		if node then
			render_line(node, false, true):render(fp.bufnr, footer_ns, 1)
		end

		vim.bo[fp.bufnr].modifiable = false
	end

	function v.footer_text()
		local fp = h.footer_popup
		if not (fp and fp.bufnr and vim.api.nvim_buf_is_valid(fp.bufnr)) then
			return nil
		end

		return table.concat(vim.api.nvim_buf_get_lines(fp.bufnr, 0, -1, false), "\n")
	end

	local function show_path()
		show_footer()
		local path = v.path()
		if float then
			pcall(function()
				h.tree_popup.border:set_text("bottom", path ~= "" and (" " .. path .. " ") or "", "center")
			end)
		else
			local win = vim.fn.bufwinid(h.bufnr)
			if win ~= -1 then
				vim.wo[win][0].winbar = path ~= "" and ("%#WayfinderPath# " .. path:gsub("%%", "%%%%")) or ""
			end
		end
	end

	vim.api.nvim_create_autocmd("CursorMoved", { buffer = h.bufnr, callback = show_path })

	-- the window that shows the tree now; in "current" layout that is
	-- whichever window holds its buffer, after <C-o> too
	local function tree_win()
		local win = vim.fn.bufwinid(h.bufnr)
		return win ~= -1 and win or nil
	end

	v.winid = function()
		return tree_win()
	end

	local function cursor_to(linenr)
		local win = tree_win()
		if win and linenr then
			vim.api.nvim_win_set_cursor(win, { linenr, 0 })
		end
	end

	-- the window to show code in. A jump from the "current" layout uses the
	-- tree's own window; from a sidebar or a float, the window the view was
	-- opened from. A preview from "current" opens one window beside the tree.
	local function code_win(preview)
		local here = tree_win()
		if opts.layout == "current" or opts.layout == nil then
			if not preview then
				return here
			end

			if v.preview_win and vim.api.nvim_win_is_valid(v.preview_win) then
				return v.preview_win
			end

			vim.cmd("rightbelow vsplit")
			v.preview_win = vim.api.nvim_get_current_win()
			return v.preview_win
		end

		if opts.source_win and opts.source_win ~= here and vim.api.nvim_win_is_valid(opts.source_win) then
			return opts.source_win
		end

		for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
			if win ~= here and vim.api.nvim_win_get_config(win).relative == "" then
				opts.source_win = win
				return win
			end
		end

		vim.cmd("rightbelow vsplit")
		opts.source_win = vim.api.nvim_get_current_win()
		return opts.source_win
	end

	-- the location of the current entry: where it is used, for a function
	-- listed for its use of something (refs) or for a change in it (impact),
	-- else where it is
	local function current_loc()
		local node = tree:get_node()
		local loc = node and (node.item.use or node.item.change or node.item.loc)
		if not loc then
			vim.notify("wayfinder: no location for this entry", vim.log.levels.WARN)
		end

		return loc
	end

	-- what changed since the commit an impact compares with
	local changes = opts.base and require("wayfinder.diff").new(opts.base) or nil
	local place
	local function show_changes(win, loc)
		if not changes then
			return
		end

		local buf = vim.api.nvim_win_get_buf(win)
		changes.old(loc.file, function(before)
			if h.is_closed() or not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then
				return
			end

			changes.mark(buf, win, before)
			-- the old lines move what is below them; not under a cursor that
			-- has moved on
			if vim.api.nvim_win_get_cursor(win)[1] == loc.line then
				place(win, loc)
			end
		end)
	end

	function place(win, loc)
		pcall(vim.api.nvim_win_set_cursor, win, { loc.line, math.max(loc.col - 1, 0) })
		vim.api.nvim_win_call(win, function()
			vim.cmd("normal! zz")
		end)
	end

	function v.jump(preview)
		if float then
			if preview then
				return v.preview()
			end

			return v.focus_code()
		end

		local loc = current_loc()
		if not loc then
			return
		end

		local back = tree_win()
		local win = code_win(preview)
		vim.api.nvim_set_current_win(win)
		vim.cmd.edit(vim.fn.fnameescape(loc.file))
		place(win, loc)
		if preview then
			show_changes(win, loc)
		end

		if preview and back and vim.api.nvim_win_is_valid(back) then
			vim.api.nvim_set_current_win(back)
		end
	end

	if float then
		-- keys for the code pane, set on whatever buffer it shows while it has
		-- the focus and removed when it loses it, so the file's own mappings
		-- are untouched afterwards; a key the buffer already maps is left alone
		local code_keys = {}
		local mapped = {}
		local function map_code(buf)
			if mapped[buf] then
				return
			end

			mapped[buf] = {}
			for key, m in pairs(code_keys) do
				if vim.fn.maparg(key, "n", false, true).buffer ~= 1 then
					vim.keymap.set("n", key, m[1], { buffer = buf, nowait = true, silent = true, desc = m[2] })
					table.insert(mapped[buf], key)
				end
			end
		end

		local function unmap_code(buf)
			for _, key in ipairs(mapped[buf] or {}) do
				pcall(vim.keymap.del, "n", key, { buffer = buf })
			end

			mapped[buf] = nil
		end

		h.on_close = function()
			for buf in pairs(mapped) do
				unmap_code(buf)
			end
		end

		vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
			group = h.group,
			callback = function()
				local buf = vim.api.nvim_get_current_buf()
				if vim.api.nvim_get_current_win() == h.code_win() and buf ~= v.objects_bufnr then
					map_code(buf)
				end
			end,
		})
		vim.api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, {
			group = h.group,
			callback = function()
				if vim.api.nvim_get_current_win() == h.code_win() then
					unmap_code(vim.api.nvim_get_current_buf())
				end
			end,
		})

		-- shows loc in the code pane. A file not open yet is loaded inside
		-- that window, so filetype and highlighting autocmds that act on the
		-- current buffer set it up as for any file.
		-- what the panes' keys are, as configured
		local hints = {
			code = keys.hint("code", { { "tree", "tree" }, { "open", "open" }, { "help", "keys" } }),
			both = keys.hint("code", { { "tree", "tree" }, { "objects", "objects" }, { "open", "open" } }),
			objects = keys.hint("objects", { { "activate", "definition" }, { "tree", "tree" }, { "mode", "code" } }),
		}
		local objects_hint =
			keys.hint("objects", { { "activate", "show below" }, { "code", "code" }, { "tree", "tree" } })
		local function set_hint()
			pcall(function()
				h.code_popup.border:set_text("bottom", hints[v.mode], "right")
			end)

			if v.mode == "both" then
				pcall(function()
					h.objects_popup.border:set_text("bottom", objects_hint, "right")
				end)
			end
		end

		local function show(loc)
			local cw = h.code_win()
			if not cw then
				return
			end

			local buf = vim.fn.bufadd(loc.file)
			if vim.api.nvim_win_get_buf(cw) ~= buf then
				local loaded = vim.api.nvim_buf_is_loaded(buf)
				-- a file open in another Neovim has a swap file; loading it
				-- here must not stop at the ATTENTION prompt, so it loads
				-- without one and is shown read-only instead (below)
				local shortmess = vim.o.shortmess
				vim.opt.shortmess:append("A")
				local ok, err = pcall(vim.api.nvim_win_call, cw, function()
					vim.api.nvim_win_set_buf(cw, buf)
				end)

				vim.o.shortmess = shortmess
				if not ok then
					return vim.notify("wayfinder: " .. tostring(err), vim.log.levels.WARN)
				end

				if not loaded and held_elsewhere(loc.file) then
					vim.bo[buf].readonly = true
				end

				vim.wo[cw].number = true
				vim.wo[cw].cursorline = true
				vim.wo[cw].winhighlight = "CursorLine:WayfinderCursorLine"
			end

			place(cw, loc)
			local rel = vim.fn.fnamemodify(loc.file, ":~:.")
			local ro = vim.bo[buf].readonly and " [RO]" or ""
			pcall(function()
				h.code_popup.border:set_text("top", (" %s:%d%s "):format(rel, loc.line, ro), "center")
			end)
			show_changes(cw, loc)
		end

		-- a deleted declaration: the file as it was, in a buffer of its own
		local old_buf
		local function show_old(node)
			local at = node.item.old
			changes.old(at.file, function(before)
				local cw = h.code_win()
				if h.is_closed() or not cw or tree:get_node() ~= node then
					return
				end

				if not (old_buf and vim.api.nvim_buf_is_valid(old_buf)) then
					old_buf = vim.api.nvim_create_buf(false, true)
				end

				changes.mark_deleted(old_buf, at, before)
				vim.api.nvim_win_set_buf(cw, old_buf)
				-- its colours, without a filetype: no language server for it
				local ft = vim.filetype.match({ filename = at.file })
				pcall(vim.treesitter.start, old_buf, ft and vim.treesitter.language.get_lang(ft))
				vim.wo[cw].number = true
				vim.wo[cw].cursorline = true
				vim.wo[cw].winhighlight = "CursorLine:WayfinderCursorLine"
				place(cw, { line = at.line, col = 1 })
				pcall(function()
					local rel = vim.fn.fnamemodify(at.file, ":~:.")
					h.code_popup.border:set_text("top", (" deleted · %s:%d "):format(rel, at.line), "center")
				end)
			end)
		end

		-- the objects of the function under the cursor, in the right pane
		local objects_buf = vim.api.nvim_create_buf(false, true)
		vim.bo[objects_buf].bufhidden = "hide"
		vim.bo[objects_buf].filetype = "wayfinder"
		v.objects_bufnr = objects_buf
		local objects_ids = { n = 0 }
		local objects_tree = NuiTree({
			bufnr = objects_buf,
			nodes = {},
			prepare_node = prepare,
			get_node_id = function(node)
				return node.id
			end,
		})
		local close_objects = h.on_close
		h.on_close = function()
			close_objects()
			-- once the layout is gone: deleting a buffer under nui's feet
			-- leaves Neovim's screen in a state its next redraw crashes on
			vim.schedule(function()
				pcall(vim.api.nvim_buf_delete, objects_buf, { force = true })
			end)
		end

		-- the function an entry stands for: itself, or a command's handler
		local function func_of(node)
			local item = node.item
			-- the objects come from wayfinder-go: only for what it reads
			if is_func(item) and item.loc and not item.interface then
				if not require("wayfinder.lang").of(item.loc.file).analyzed or require("wayfinder").missing() then
					return nil
				end

				return item.loc, item.label
			end

			if item.kind == "command" then
				for _, id in ipairs(node:get_child_ids()) do
					local c = tree:get_node(id)
					if c.item.kind == "handler" and c.item.loc then
						return c.item.loc, c.item.label
					end
				end
			end
		end

		local function render_objects(title, items)
			local both = v.mode == "both"
			local cw = both and h.objects_win() or h.code_win()
			if not cw then
				return
			end

			objects_ids.n = 0
			objects_tree:set_nodes(build(items, objects_ids))
			for _, n in ipairs(objects_tree:get_nodes()) do
				n:expand()
			end

			objects_tree:render()
			if vim.api.nvim_win_get_buf(cw) ~= objects_buf then
				vim.api.nvim_win_set_buf(cw, objects_buf)
				for k, val in pairs(win_opts) do
					vim.wo[cw][0][k] = val
				end
			end

			pcall(vim.api.nvim_win_set_cursor, cw, { 1, 0 })
			pcall(function()
				local p = both and h.objects_popup or h.code_popup
				p.border:set_text("top", " " .. title .. " ", "center")
			end)
		end

		-- text cut into lines of at most width columns, at spaces
		local function wrap(text, width)
			local lines, line = {}, ""
			for word in text:gmatch("%S+") do
				if line ~= "" and #line + 1 + #word > width then
					lines[#lines + 1] = line
					line = word
				else
					line = line == "" and word or (line .. " " .. word)
				end
			end

			if line ~= "" then
				lines[#lines + 1] = line
			end

			return lines
		end

		-- what is not a function has no objects: the pane shows the entry
		-- itself in full instead, its description, every badge on a line of
		-- its own, and its whole doc comment
		local function about(node)
			local item = node.item
			local cw = (v.mode == "both" and h.objects_win()) or h.code_win()
			local width = math.max((cw and vim.api.nvim_win_get_width(cw) or 60) - 6, 30)
			local items = {}
			if item.detail and item.detail ~= "" then
				for _, l in ipairs(wrap(item.detail, width)) do
					items[#items + 1] = { label = l, kind = "about" }
				end
			end

			for _, b in ipairs(item.badges or {}) do
				items[#items + 1] = { label = b, kind = "badge" }
			end

			local doc = item.doc or ""
			if doc ~= "" and doc ~= item.detail then
				for paragraph in (doc .. "\n\n"):gmatch("(.-)\n%s*\n") do
					if paragraph:match("%S") then
						items[#items + 1] = { label = "", kind = "doc" }
						for _, l in ipairs(wrap(paragraph, width)) do
							items[#items + 1] = { label = l, kind = "doc" }
						end
					end
				end
			end

			if #items == 0 then
				items[1] = { label = "nothing more to say about it", kind = "outside" }
			end

			return items
		end

		local function show_objects(node)
			local loc, name = func_of(node)
			if not loc then
				return render_objects(node.item.label, about(node))
			end

			local f = funcs.get(loc)
			if f and f.objects then
				return render_objects(("%s · %s"):format(name, f.objects.label), f.objects.children)
			end

			if f and f.error then
				return render_objects(name, { { label = f.error, kind = "unresolved" } })
			end

			render_objects(name, { { label = "loading…", kind = "outside" } })
			funcs.fetch({ loc }, fctx, function(err)
				if h.is_closed() then
					return
				end

				if err then
					return render_objects(name, { { label = err, kind = "unresolved" } })
				end

				-- only if that entry is still the one under the cursor
				if v.mode ~= "code" and tree:get_node() == node then
					show_objects(node)
				end
			end)
		end

		function v.preview()
			if not h.code_win() then
				return
			end

			local node = tree:get_node()
			if not node then
				return
			end

			if v.mode ~= "code" then
				show_objects(node)
			end

			if v.mode ~= "objects" and node.item.loc then
				show(node.item.use or node.item.change or node.item.loc)
			elseif v.mode ~= "objects" and node.item.old and changes then
				show_old(node)
			end
		end

		-- O: the right pane shows the code, the objects above the code (where
		-- the float is tall enough), or the objects alone
		function v.toggle_mode()
			if v.mode == "code" then
				v.mode = h.can_stack and "both" or "objects"
			elseif v.mode == "both" then
				v.mode = "objects"
			else
				v.mode = "code"
			end

			h.set_pane(true, v.mode == "both")
			set_hint()
			v.preview()
		end

		-- p: hide the right pane, so the tree gets the whole width, or show it
		function v.toggle_pane()
			h.set_pane(not h.pane)
			if h.pane then
				set_hint()
				v.preview()
			end
		end

		-- the pane follows the cursor; a short debounce keeps a held j from
		-- loading every file it passes
		local timer = vim.uv.new_timer()
		vim.api.nvim_create_autocmd("CursorMoved", {
			group = h.group,
			buffer = h.bufnr,
			callback = function()
				timer:stop()
				timer:start(
					40,
					0,
					vim.schedule_wrap(function()
						if not h.is_closed() and vim.api.nvim_get_current_win() == h.winid then
							v.preview()
						end
					end)
				)
			end,
		})
		local close = h.on_close
		h.on_close = function()
			timer:stop()
			timer:close()
			close()
		end

		function v.focus_code()
			if not h.pane then
				h.set_pane(true)
				set_hint()
			end

			if v.mode == "objects" then
				v.preview()
				return vim.api.nvim_set_current_win(h.code_win())
			end

			-- objects above the code: they come along, the code gets the focus
			if v.mode == "both" then
				v.preview()
			end

			local loc = current_loc()
			if loc then
				show(loc)
				vim.api.nvim_set_current_win(h.code_win())
			elseif old_buf and vim.api.nvim_win_get_buf(h.code_win()) == old_buf then
				vim.api.nvim_set_current_win(h.code_win())
			end
		end

		function v.focus_tree()
			if vim.api.nvim_win_is_valid(h.winid) then
				vim.api.nvim_set_current_win(h.winid)
			end
		end

		-- opens the code for real in the window below and closes the float:
		-- from the tree, the entry's location; from the code pane, where the
		-- cursor is now
		function v.open()
			local file, pos
			if vim.api.nvim_get_current_win() == h.code_win() then
				if vim.api.nvim_get_current_buf() == old_buf then
					return vim.notify("wayfinder: this code is deleted: there is no file to open", vim.log.levels.INFO)
				end

				file = vim.api.nvim_buf_get_name(0)
				pos = vim.api.nvim_win_get_cursor(0)
			else
				local loc = current_loc()
				if not loc then
					return
				end

				file, pos = loc.file, { loc.line, math.max(loc.col - 1, 0) }
			end

			h.close()
			local win = opts.source_win
			if not (win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_config(win).relative == "") then
				win = vim.api.nvim_get_current_win()
			end

			vim.api.nvim_set_current_win(win)
			vim.cmd.edit(vim.fn.fnameescape(file))
			pcall(vim.api.nvim_win_set_cursor, win, pos)
			vim.cmd("normal! zz")
		end

		-- window motions do not reach between floats, so the panes take the
		-- usual ones themselves: <C-h>/<C-l> and Vim's own <C-w>h/<C-w>l
		-- up to the objects, where they are above the code
		local function focus_objects()
			local ow = h.objects_win()
			if ow then
				vim.api.nvim_set_current_win(ow)
			end
		end

		for key, fn in
			pairs(keys.map("code", {
				tree = v.focus_tree,
				objects = focus_objects,
				open = v.open,
				-- g? by default, not ?: in the code ? is Vim's backward search
				help = function()
					local lines, marks = keys.help("code", help.code)
					v.popup = popup(h, "wayfinder: code pane", lines, keys.of("code", "help"), marks)
				end,
			}))
		do
			code_keys[key] = fn -- {function, description}
		end

		-- the objects pane's own keys: Enter shows an object's definition (the
		-- pane turns to code), q goes back, O turns to code
		local function objects_enter()
			local node = objects_tree:get_node()
			if not node then
				return
			end

			if #node:get_child_ids() > 0 then
				if node:is_expanded() then
					node:collapse()
				else
					node:expand()
				end

				return objects_tree:render()
			end

			if node.item.loc and v.mode == "both" then
				-- the code below shows it, the cursor stays for the next one
				show(node.item.loc)
			elseif node.item.loc then
				v.mode = "code"
				set_hint()
				show(node.item.loc)
			end
		end

		local function down_to_code()
			local cw = h.code_win()
			if v.mode == "both" and cw then
				vim.api.nvim_set_current_win(cw)
			end
		end

		keys.bind(objects_buf, "objects", {
			activate = objects_enter,
			tree = v.focus_tree,
			code = down_to_code,
			mode = function()
				v.toggle_mode()
				v.focus_tree()
			end,
			help = function()
				local lines, marks = keys.help("objects", help.objects)
				v.popup = popup(h, "wayfinder: objects", lines, keys.of("objects", "help"), marks)
			end,
		})

		set_hint()
	end

	-- fills in the signatures of loaded functions, all of one level in one
	-- call, after they are shown: loading a level stays as quick as before
	local function fill_signatures(nodes)
		local locs = {}
		for _, n in ipairs(nodes) do
			if is_func(n.item) and n.item.loc and not n.item.sig and not n.item.interface then
				locs[#locs + 1] = n.item.loc
			end
		end

		if #locs == 0 then
			return
		end

		funcs.fetch(locs, fctx, function()
			if h.is_closed() or not vim.api.nvim_buf_is_valid(h.bufnr) then
				return
			end

			for _, n in ipairs(nodes) do
				local f = funcs.get(n.item.loc)
				if f and f.short then
					n.item.sig = f.short
				end
			end

			tree:render()
		end)
	end

	-- an entry the CLI fills in: a package with its whole view, the
	-- commands of the module
	local function load_expand(node, done)
		require("wayfinder.cli").run(fctx.bin, node.item.expand, opts.root, function(doc, err)
			node.loading = false
			if h.is_closed() or not vim.api.nvim_buf_is_valid(h.bufnr) then
				return
			end

			if err then
				tree:render()
				return vim.notify("wayfinder: " .. err, vim.log.levels.WARN)
			end

			for _, w in ipairs(doc.warnings or {}) do
				vim.notify("wayfinder: " .. w, vim.log.levels.WARN)
			end

			local items, root = require("wayfinder.cli").children(doc)
			-- what goes below the view: the packages below a package's directory
			if node.item.more then
				items = vim.list_extend(vim.list_extend({}, items), node.item.more)
			end
			if root then
				-- the package's own line now carries what its view knows
				-- (keeping what only the module knew: the packages below it)
				local kept = vim.tbl_filter(function(b)
					return b:match(" below$") ~= nil
				end, node.item.badges or {})
				node.item.badges = vim.list_extend(vim.list_extend({}, root.badges or {}), kept)
				node.item.doc = root.doc
				node.item.detail = root.detail or node.item.detail
			end

			node.loaded = true
			tree:set_nodes(build(items, ids), node:get_id())
			node:expand()
			tree:render()
			show_footer()
			if #items == 0 then
				vim.notify("wayfinder: nothing found for " .. node.item.label, vim.log.levels.INFO)
			end

			if done then
				done(items)
			end
		end)
	end

	-- loads a lazy entry's children (from the CLI, or from gopls), then
	-- opens it
	function v.load(node, done)
		if node.loading then
			return
		end

		node.loading = true
		tree:render()
		if node.item.expand then
			return load_expand(node, done)
		end

		require("wayfinder.calls").children(
			node.item,
			{ root = opts.root, module = opts.module },
			vim.schedule_wrap(function(items, err)
				node.loading = false
				if h.is_closed() or not vim.api.nvim_buf_is_valid(h.bufnr) then
					return
				end

				if err then
					tree:render()
					return vim.notify("wayfinder: " .. err, vim.log.levels.WARN)
				end

				node.loaded = true
				tree:set_nodes(build(items, ids), node:get_id())
				node:expand()
				tree:render()
				local kids = {}
				for _, id in ipairs(node:get_child_ids()) do
					kids[#kids + 1] = tree:get_node(id)
				end

				fill_signatures(kids)
				if #items == 0 then
					vim.notify("wayfinder: " .. node.item.label .. " calls nothing in this module", vim.log.levels.INFO)
				end

				if done then
					done(items)
				end
			end)
		)
	end

	local function open_node(node)
		if node.lazy and not node.loaded then
			return v.load(node)
		end

		if node:expand() then
			tree:render()
		end
	end

	function v.toggle()
		local node = tree:get_node()
		if not node then
			return
		end

		if node:is_expanded() and #node:get_child_ids() > 0 then
			if node:collapse() then
				tree:render()
			end
		else
			open_node(node)
		end
	end

	function v.expand()
		local node = tree:get_node()
		if node then
			open_node(node)
		end
	end

	function v.collapse_or_parent()
		local node = tree:get_node()
		if not node then
			return
		end

		if node:is_expanded() and #node:get_child_ids() > 0 and node:collapse() then
			return tree:render()
		end

		local parent_id = node:get_parent_id()
		if parent_id then
			local _, linenr = tree:get_node(parent_id)
			cursor_to(linenr)
		end
	end

	local function each(node, f)
		f(node)
		for _, id in ipairs(node:get_child_ids()) do
			each(tree:get_node(id), f)
		end
	end

	-- expands what is loaded; calls not fetched yet stay closed, so one key
	-- never sets off a cascade of gopls requests
	function v.expand_all()
		local node = tree:get_node()
		if node then
			each(node, function(n)
				if not (n.lazy and not n.loaded) then
					n:expand()
				end
			end)

			tree:render()
		end
	end

	function v.collapse_all()
		for _, root in ipairs(tree:get_nodes()) do
			each(root, function(n)
				n:collapse()
			end)
		end

		tree:render()
		cursor_to(1)
	end

	function v.show(node)
		node = node or tree:get_node()
		if not node then
			return
		end

		local item = node.item
		local lines, marks = {}, {}
		local function add(text, group)
			lines[#lines + 1] = text
			if group and text ~= "" then
				marks[#marks + 1] = { #lines - 1, 0, #text, group }
			end
		end

		local function gap()
			if #lines > 0 and lines[#lines] ~= "" then
				lines[#lines + 1] = ""
			end
		end

		add(item.label, kind_hl(item.kind))
		if item.badges and #item.badges > 0 then
			local line, col = {}, 0
			for _, b in ipairs(item.badges) do
				local text = "[" .. b .. "]"
				marks[#marks + 1] = {
					#lines,
					col,
					col + #text,
					b:sub(1, 1) == "$" and "WayfinderEnv" or "WayfinderBadge",
				}
				line[#line + 1] = text
				col = col + #text + 1
			end

			lines[#lines + 1] = table.concat(line, " ")
		end

		if item.detail and not is_func(item) then
			gap()
			for _, l in ipairs(vim.split(item.detail, "\n")) do
				add(l)
			end
		end

		if item.doc and item.doc ~= "" then
			gap()
			for _, l in ipairs(vim.split(item.doc, "\n")) do
				add(l)
			end
		end

		local f = is_func(item) and funcs.get(item.loc) or nil
		if f and f.signature then
			gap()
			local spans = go_spans(f.signature)
			if spans then
				lines[#lines + 1] = f.signature
				for _, sp in ipairs(spans) do
					marks[#marks + 1] = { #lines - 1, sp[1], sp[2], sp[3] }
				end
			else
				add(f.signature, "WayfinderSig")
			end
		end

		local doc = (is_func(item) and item.loc) and godoc.doc(item.loc.file, item.loc.line) or {}
		if #doc > 0 then
			gap()
			for _, l in ipairs(doc) do
				add(l)
			end
		end

		if item.loc then
			gap()
			add(("%s:%d"):format(vim.fn.fnamemodify(item.loc.file, ":~:."), item.loc.line), "WayfinderDetail")
		end

		v.popup = popup(h, item.kind, lines, keys.of("tree", "info"), marks)
	end

	-- K on a function whose signature is not fetched yet fetches it first,
	-- then shows the entry K was pressed on, if the tree still has the focus
	local show = v.show
	function v.show()
		local node = tree:get_node()
		if
			node
			and is_func(node.item)
			and node.item.loc
			and not funcs.get(node.item.loc)
			and not node.item.interface
		then
			return funcs.fetch({ node.item.loc }, fctx, function()
				if not h.is_closed() and tree_win() and vim.api.nvim_get_current_win() == tree_win() then
					show(node)
				end
			end)
		end

		show(node)
	end

	-- every entry, collapsed ones too, in tree order
	local function all_nodes()
		local out = {}
		local function walk(nodes)
			for _, node in ipairs(nodes) do
				out[#out + 1] = node
				local kids = {}
				for _, id in ipairs(node:get_child_ids()) do
					kids[#kids + 1] = tree:get_node(id)
				end

				walk(kids)
			end
		end

		walk(tree:get_nodes())
		return out
	end

	v.all_nodes = all_nodes

	-- puts item, a group of its own, last among the roots, in place of the
	-- one of that kind there was, and goes to it; nil only removes that
	function v.set_group(kind, item)
		for _, node in ipairs(tree:get_nodes()) do
			if node.item.kind == kind then
				tree:remove_node(node:get_id())
			end
		end

		if not item then
			tree:render()
			return show_path()
		end

		local group = build({ item }, ids)[1]
		tree:add_node(group)
		group:expand()
		v.reveal(group)
	end

	-- opens the parents of node, puts the cursor on it, and lets the code
	-- pane follow
	function v.reveal(node)
		local parent = node:get_parent_id()
		local chain = {}
		while parent do
			local p = tree:get_node(parent)
			table.insert(chain, 1, p)
			parent = p:get_parent_id()
		end

		for _, p in ipairs(chain) do
			p:expand()
		end

		tree:render()
		local _, linenr = tree:get_node(node:get_id())
		local win = tree_win()
		if win and linenr then
			vim.api.nvim_set_current_win(win)
			vim.api.nvim_win_set_cursor(win, { linenr, 0 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = h.bufnr })
			if float then
				pcall(v.preview)
			end
		end
	end

	-- / finds any entry by its path and description: all commands, and the
	-- handlers and calls loaded so far. Telescope when it is there (with the
	-- code as preview), else vim.ui.select.
	-- what a search finds first: commands by their name, then functions and
	-- the commands of a package by its name, then commands by what they do,
	-- then flags and their environment variables. Within a tier, the
	-- fuzzy match decides.
	local function tier(prompt, e)
		local p = prompt:lower()
		local function has(s)
			return s and s:lower():find(p, 1, true) ~= nil
		end

		-- only a real match places an entry; letters spread across a line
		-- (s…e…m…q) put it after everything else
		local anywhere = has(e.path) or has(e.where) or has(e.desc)
		if e.kind == "command" then
			if has(e.name) then
				return 0
			end

			if has(e.pkg) then
				return 1
			end

			return anywhere and 2 or 4
		end

		if e.func then
			return has(e.name) and 1 or (anywhere and 2 or 4)
		end

		if e.kind == "flag" then
			return anywhere and 3 or 4
		end

		return anywhere and 2 or 4
	end

	local function tiered(sorter)
		local score = sorter.scoring_function
		sorter.scoring_function = function(self, prompt, line, entry, ...)
			local s = score(self, prompt, line, entry, ...)
			if s < 0 or prompt == "" or not (entry and entry.value) then
				return s
			end

			return s + 1000 * tier(prompt, entry.value)
		end

		return sorter
	end

	v.search_tier = tier -- for tests

	function v.search()
		local entries = {}
		for _, node in ipairs(all_nodes()) do
			local item = node.item
			if item.kind ~= "outside" and item.kind ~= "flags" then
				local desc = (item.kind == "command") and item.detail or (is_func(item) and synopsis(node)) or nil
				-- a command's package, so it is found by where it lives too, and
				-- a flag's environment variables
				local where = item.kind == "command" and item.pkg and (" · " .. item.pkg) or ""
				if item.kind == "flag" then
					for _, b in ipairs(item.badges or {}) do
						if b:sub(1, 1) == "$" then
							where = where .. " " .. b
						end
					end
				end

				entries[#entries + 1] = {
					node = node,
					path = v.path(node),
					where = where,
					desc = desc,
					loc = item.loc,
					kind = item.kind,
					name = item.label:match("^%S+") or item.label,
					pkg = item.pkg,
					func = is_func(item),
				}
			end
		end

		local back = tree_win()
		local function done(entry)
			h.picking = false
			if entry then
				vim.schedule(function()
					v.reveal(entry.node)
				end)
			elseif back and vim.api.nvim_win_is_valid(back) then
				vim.api.nvim_set_current_win(back)
			end
		end

		h.picking = true
		local ok, pickers = pcall(require, "telescope.pickers")
		if not ok then
			return vim.ui.select(entries, {
				prompt = "wayfinder: find",
				format_item = function(e)
					return e.path .. e.where .. (e.desc and ("  " .. e.desc) or "")
				end,
			}, done)
		end

		local finders = require("telescope.finders")
		local conf = require("telescope.config").values
		local actions = require("telescope.actions")
		local state = require("telescope.actions.state")
		pickers
			.new({}, {
				prompt_title = "wayfinder: find",
				finder = finders.new_table({
					results = entries,
					entry_maker = function(e)
						return {
							value = e,
							ordinal = e.path .. e.where .. " " .. (e.desc or ""),
							display = function()
								local text = e.path .. e.where .. (e.desc and ("  " .. e.desc) or "")
								local w = #e.path + #e.where
								return text,
									{
										{ { 0, #e.path }, "WayfinderCommand" },
										{ { #e.path, w }, "WayfinderWhere" },
										{ { w, #text }, "WayfinderDetail" },
									}
							end,
							filename = e.loc and e.loc.file,
							lnum = e.loc and e.loc.line,
							col = e.loc and e.loc.col,
						}
					end,
				}),
				sorter = tiered(conf.generic_sorter({})),
				previewer = conf.grep_previewer({}),
				attach_mappings = function(prompt_bufnr)
					actions.select_default:replace(function()
						local sel = state.get_selected_entry()
						actions.close(prompt_bufnr)
						done(sel and sel.value)
					end)

					-- however the picker closes without a choice, the float
					-- must stop waiting for it
					vim.api.nvim_create_autocmd("BufWipeout", {
						buffer = prompt_bufnr,
						once = true,
						callback = function()
							vim.schedule(function()
								if h.picking then
									done(nil)
								end
							end)
						end,
					})
					return true
				end,
			})
			:find()
	end

	function v.help()
		local lines, marks = keys.help("tree", float and help.float or help.window)
		v.popup = popup(h, "wayfinder keys", lines, keys.of("tree", "help"), marks)
	end

	-- <CR> works like a file explorer: it opens and closes what has children
	-- and jumps from a leaf, such as a handler
	function v.activate()
		local node = tree:get_node()
		if not node then
			return
		end

		-- without gopls a handler's calls cannot be listed: <CR> then does
		-- what it does on any leaf, and says once why
		if
			node.lazy
			and not node.loaded
			and not node.item.expand
			and not require("wayfinder.calls").client(opts.root or "")
		then
			if not v.hinted then
				v.hinted = true
				vim.notify("wayfinder: start gopls (open a Go file of the module) to see what handlers call")
			end

			return v.jump(false)
		end

		if expandable(node) then
			v.toggle()
		else
			v.jump(false)
		end
	end

	-- gr: who calls the function under the cursor, as a group below it
	function v.callers()
		local node = tree:get_node()
		if not node or not is_func(node.item) or node.item.interface then
			return vim.notify("wayfinder: gr lists the callers of a function", vim.log.levels.INFO)
		end

		local function add()
			require("wayfinder.calls").callers(
				node.item,
				{ root = opts.root, module = opts.module },
				vim.schedule_wrap(function(items, err)
					if h.is_closed() or not vim.api.nvim_buf_is_valid(h.bufnr) then
						return
					end

					if err then
						return vim.notify("wayfinder: " .. err, vim.log.levels.WARN)
					end

					for _, id in ipairs(node:get_child_ids()) do
						if tree:get_node(id).item.kind == "callers" then
							tree:remove_node(id)
						end
					end

					local group = build({
						{ label = ("callers (%d)"):format(#items), kind = "callers", children = items },
					}, ids)[1]
					tree:add_node(group, node:get_id())
					group:expand()
					node:expand()
					tree:render()
					v.reveal(group)
					fill_signatures(vim.tbl_map(function(id)
						return tree:get_node(id)
					end, group:get_child_ids()))
				end)
			)
		end

		-- its calls first, so they and the callers do not replace each other
		if node.lazy and not node.loaded then
			return v.load(node, function()
				vim.schedule(add)
			end)
		end

		add()
	end

	-- -: up to the entry this one belongs to
	function v.parent()
		local node = tree:get_node()
		local parent = node and node:get_parent_id()
		if parent then
			v.reveal(tree:get_node(parent))
		end
	end

	-- where the cursor is, as the labels from a root down to it
	function v.position()
		local labels = {}
		local node = tree:get_node()
		while node do
			table.insert(labels, 1, node.item.label)
			local parent = node:get_parent_id()
			node = parent and tree:get_node(parent)
		end

		return labels
	end

	-- comes back to a position, opening (and loading) what leads to it, as
	-- far as it is still there
	function v.restore(labels)
		local function step(nodes, i, last)
			local found
			for _, n in ipairs(nodes) do
				if n.item.label == labels[i] then
					found = n
					break
				end
			end

			if not found then
				return last and v.reveal(last)
			end

			if i == #labels then
				return v.reveal(found)
			end

			local function deeper()
				step(tree:get_nodes(found:get_id()), i + 1, found)
			end

			if found.lazy and not found.loaded then
				return v.load(found, function()
					vim.schedule(deeper)
				end)
			end

			deeper()
		end

		step(tree:get_nodes(), 1, nil)
	end

	-- gp: the package of the entry under the cursor, in its own view;
	-- <C-o> comes back
	function v.goto_package()
		local node = tree:get_node()
		local item = node and node.item
		if not item then
			return
		end

		local target
		if item.kind == "package" and item.expand then
			target = item.expand[2]
		elseif item.loc then
			target = vim.fn.fnamemodify(item.loc.file, ":h")
		else
			return vim.notify("wayfinder: this entry has no package", vim.log.levels.INFO)
		end

		require("wayfinder").navigate("pkg", { target = target }, v)
	end

	-- <C-o>: back to the view before; without one, Vim's own jump back
	function v.back()
		local wf = require("wayfinder")
		if wf.can_back() then
			return wf.back(v)
		end

		pcall(vim.cmd, 'execute "normal! \\<C-o>"')
	end

	local actions = {
		activate = v.activate,
		toggle = v.toggle,
		expand = v.expand,
		collapse = v.collapse_or_parent,
		expand_all = v.expand_all,
		collapse_all = v.collapse_all,
		parent = v.parent,
		jump = function()
			v.jump(false)
		end,
		open = function()
			if float then
				v.open()
			else
				v.jump(false)
			end
		end,
		preview = float and v.toggle_pane or function()
			v.jump(true)
		end,
		package = v.goto_package,
		back = v.back,
		callers = v.callers,
		test = function()
			require("wayfinder.testrun").run(v, opts.bin, opts.root)
		end,
		diff = function()
			if not changes then
				return vim.notify("wayfinder: only the impact view shows what changed", vim.log.levels.INFO)
			end

			changes.on = not changes.on
			changes.clear()
			if changes.on then
				v.jump(true)
			end
		end,
		info = v.show,
		search = v.search,
		details = v.toggle_details,
		help = v.help,
		close = v.close,
	}
	if float then
		actions.focus_code = v.focus_code
		actions.mode = v.toggle_mode
	end

	keys.bind(h.bufnr, "tree", actions)
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = h.bufnr,
		once = true,
		callback = function()
			require("wayfinder.testrun").stop(v)
			if changes then
				changes.clear()
			end
		end,
	})

	-- the document, when the view opened before it was read (a line saying
	-- so stands in until then)
	function v.set_doc(new, title)
		ids.n = 0
		tree:set_nodes(build(new.roots, ids))
		expand_to(tree:get_nodes(), opts.expand or 0)
		tree:render()
		opts.module = new.module or opts.module
		if changes then
			changes.clear()
		end

		changes = new.base and require("wayfinder.diff").new(new.base) or nil
		if title and float then
			pcall(function()
				h.tree_popup.border:set_text("top", " wayfinder: " .. title .. " ", "center")
			end)
		end

		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = h.bufnr })
		show_path()
		if float then
			pcall(v.preview)
		end
	end

	show_path()
	-- only now, so a file that fails to show cannot leave the tree without keys
	if float then
		local ok, err = pcall(v.preview)
		if not ok then
			vim.notify("wayfinder: " .. tostring(err), vim.log.levels.WARN)
		end
	end

	return v
end

-- for the objects sidebar, which renders objects as the viewer does
M.build = build
M.render_line = render_line
M.win_opts = win_opts
M.held_elsewhere = held_elsewhere

return M
