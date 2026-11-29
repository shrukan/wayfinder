-- Hover: what the language server says about the symbol under the cursor,
-- laid out: its declaration first, highlighted as code (no ``` fences), then
-- for Go what wayfinder knows about it (used ×n in m pkgs, complex n,
-- effects), then its doc. A link that ends the doc (pkg.go.dev) moves out
-- of the text onto a key. Any server that answers textDocument/hover will
-- do; the Go facts need wayfinder-go.
local M = {}

-- the open hover: win, buf, the window and buffer it is about (source,
-- source_buf), the cursor there, the links in it, and its autocmds
local h

local ns = vim.api.nvim_create_namespace("wayfinder_hover")

local function notify(msg, level)
	vim.notify("wayfinder: " .. msg, level or vim.log.levels.INFO)
end

local function valid()
	return h ~= nil and vim.api.nvim_win_is_valid(h.win)
end

local function config()
	return require("wayfinder").config.hover
end

-- the markdown of a hover answer: MarkupContent, a MarkedString, or a list
-- of them
local function markdown(contents)
	if type(contents) == "string" then
		return contents
	end

	if contents.kind then
		return contents.value or ""
	end

	if contents.language then
		return ("```%s\n%s\n```"):format(contents.language, contents.value or "")
	end

	local parts = {}
	for _, c in ipairs(contents) do
		parts[#parts + 1] = markdown(c)
	end

	return table.concat(parts, "\n\n")
end

-- markdown as blocks: {code, lang, lines}, {rule}, {text, lines} (one per
-- paragraph, its soft-wrapped lines joined; lists and headings keep their
-- own lines)
local function blocks(md)
	local out, para, code = {}, nil, nil
	local function flush()
		if para and #para > 0 then
			out[#out + 1] = { kind = "text", lines = para }
		end

		para = nil
	end

	for _, line in ipairs(vim.split(md, "\n", { plain = true })) do
		if code then
			if line:match("^%s*```+%s*$") then
				out[#out + 1] = code
				code = nil
			else
				code.lines[#code.lines + 1] = line
			end
		elseif line:match("^%s*```") then
			flush()
			code = { kind = "code", lang = line:match("^%s*```+%s*([%w_+%-]*)"), lines = {} }
		elseif line:match("^%s*[-*_]%s*[-*_]%s*[-*_][-*_%s]*$") then
			flush()
			out[#out + 1] = { kind = "rule" }
		elseif vim.trim(line) == "" then
			flush()
		else
			para = para or {}
			local own = line:match("^%s*[-*+]%s")
				or line:match("^%s*%d+[.)]%s")
				or line:match("^#")
				or line:match("^    ")
			if own or #para == 0 then
				para[#para + 1] = line
			else
				para[#para] = para[#para] .. " " .. vim.trim(line)
			end
		end
	end

	flush()
	if code then
		out[#out + 1] = code
	end

	return out
end

-- one line of markdown text as shown: `code` and [label](url) without their
-- marks, escapes undone, ** dropped (__ is left: it is in names); with the ranges to colour and the
-- links, by byte
local function inline(text)
	local parts, len, marks, links = {}, 0, {}, {}
	local function put(str, hl, url)
		local start = len
		parts[#parts + 1] = str
		len = len + #str
		if hl then
			marks[#marks + 1] = { start, len, hl }
		end

		if url then
			links[#links + 1] = { start, len, url }
		end
	end

	local heading = text:match("^#+%s+(.*)$")
	if heading then
		text = heading
	end

	local i, n = 1, #text
	while i <= n do
		local c = text:sub(i, i)
		if c == "\\" and text:sub(i + 1, i + 1):match("%p") then
			put(text:sub(i + 1, i + 1))
			i = i + 2
		elseif c == "`" and text:find("`", i + 1, true) then
			local j = text:find("`", i + 1, true)
			put(text:sub(i + 1, j - 1), "WayfinderHoverCode")
			i = j + 1
		elseif c == "[" and text:match("^%[.-%]%([^)]*%)", i) then
			local label, url, after = text:match("^%[(.-)%]%(([^)]*)%)()", i)
			label = label:gsub("`", ""):gsub("\\(%p)", "%1")
			put(label, "WayfinderHoverLink", url)
			i = after
		elseif text:sub(i, i + 1) == "**" then
			i = i + 2
		else
			local j = text:find("[\\`%[%*]", i + 1) or n + 1
			put(text:sub(i, j - 1))
			i = j
		end
	end

	if heading then
		marks[#marks + 1] = { 0, len, "Title" }
	end

	return table.concat(parts), marks, links
end

-- highlights code as its language's treesitter grammar does, where there is
-- one: marks {row, col, end_row, end_col, hl} from row0 on
local function highlight(lang, lines, row0, marks)
	lang = vim.treesitter.language.get_lang(lang or "") or lang
	if not lang or lang == "" then
		return
	end

	local src = table.concat(lines, "\n")
	local ok, parser = pcall(vim.treesitter.get_string_parser, src, lang)
	local okq, query = pcall(vim.treesitter.query.get, lang, "highlights")
	if not ok or not okq or not query then
		return
	end

	local tree = parser:parse()[1]
	for id, node in query:iter_captures(tree:root(), src, 0, -1) do
		local name = query.captures[id]
		if not name:match("^_") and name ~= "spell" and name ~= "nospell" and name ~= "conceal" then
			local sr, sc, er, ec = node:range()
			marks[#marks + 1] = { row0 + sr, sc, row0 + er, ec, "@" .. name .. "." .. lang }
		end
	end
end

-- a paragraph that is links and nothing else: where to read more, which
-- the footer offers instead
local function only_links(b)
	if b.kind ~= "text" or #b.lines ~= 1 then
		return nil
	end

	local text, _, links = inline(b.lines[1])
	if #links == 0 then
		return nil
	end

	local covered = 0
	for _, l in ipairs(links) do
		covered = covered + (l[2] - l[1])
	end

	return covered >= #vim.trim(text) - #links and links or nil
end

--- The hover's lines from the server's markdown and wayfinder's facts:
--- lines, marks {row, col, end_row, end_col, hl}, links {row, col, end,
--- url}, the link the doc ends with (more), and the width it needs.
function M.layout(md, facts, max_width)
	local bs = blocks(md)
	local more
	if #bs > 0 then
		local links = only_links(bs[#bs])
		if links then
			more = links[1][3]
			table.remove(bs)
		end
	end

	while #bs > 0 and bs[#bs].kind == "rule" do
		table.remove(bs)
	end

	-- the width: the longest code line, or the text up to max_width
	local width = 20
	for _, b in ipairs(bs) do
		for _, l in ipairs(b.lines or {}) do
			local w = vim.fn.strdisplaywidth(b.kind == "code" and l or (inline(l)))
			width = math.max(width, math.min(w, max_width))
		end
	end

	if facts and #facts > 0 then
		width = math.max(width, math.min(vim.fn.strdisplaywidth(table.concat(facts, " · ")), max_width))
	end

	local lines, marks, links = {}, {}, {}
	local rule = string.rep("─", width)
	local function separate()
		if #lines > 0 and lines[#lines] ~= rule then
			lines[#lines + 1] = rule
			marks[#marks + 1] = { #lines - 1, 0, #lines - 1, #rule, "WayfinderBorder" }
		end
	end

	local function put_facts()
		if facts and #facts > 0 then
			local text = table.concat(facts, " · ")
			lines[#lines + 1] = text
			marks[#marks + 1] = { #lines - 1, 0, #lines - 1, #text, "WayfinderBadge" }
		end

		facts = nil
	end

	local last
	for _, b in ipairs(bs) do
		if b.kind == "code" then
			if last == "text" then
				separate()
			end

			highlight(b.lang, b.lines, #lines, marks)
			vim.list_extend(lines, b.lines)
			put_facts()
		elseif b.kind == "rule" then
			separate()
		else
			if last == "code" then
				separate()
			elseif last == "text" then
				lines[#lines + 1] = ""
			end

			for _, l in ipairs(b.lines) do
				local text, ms, ls = inline(l)
				lines[#lines + 1] = text
				for _, m in ipairs(ms) do
					marks[#marks + 1] = { #lines - 1, m[1], #lines - 1, m[2], m[3] }
				end

				for _, k in ipairs(ls) do
					links[#links + 1] = { #lines - 1, k[1], k[2], k[3] }
				end
			end
		end

		last = b.kind ~= "rule" and b.kind or last
	end

	-- no declaration to put them under: the facts come first
	if facts and #facts > 0 then
		local body, body_marks = lines, marks
		lines, marks = {}, {}
		put_facts()
		separate()
		local shift = #lines
		vim.list_extend(lines, body)
		for _, m in ipairs(body_marks) do
			marks[#marks + 1] = { m[1] + shift, m[2], m[3] + shift, m[4], m[5] }
		end

		for _, k in ipairs(links) do
			k[1] = k[1] + shift
		end
	end

	return { lines = lines, marks = marks, links = links, more = more, width = width }
end

-- what wayfinder knows of the Go declaration at def: the badges of the
-- entries of its package's view that stand for it. Only for the module the
-- code is in; the package's view is kept for the session
local function facts(def, root, cb)
	local bin = require("wayfinder").config.bin
	if not root or vim.fn.executable(bin) ~= 1 or not vim.startswith(def.file, root .. "/") then
		return cb(nil)
	end

	require("wayfinder.cli").run(bin, { "pkg", vim.fs.dirname(def.file) }, root, function(doc)
		if not doc then
			return cb(nil)
		end

		local out, seen = {}, {}
		local function walk(nodes)
			for _, n in ipairs(nodes or {}) do
				if n.kind ~= "package" and n.loc and n.loc.file == def.file and n.loc.line == def.line then
					for _, b in ipairs(n.badges or {}) do
						if not seen[b] then
							seen[b] = true
							out[#out + 1] = b
						end
					end
				end

				walk(n.children)
			end
		end

		walk(doc.roots)
		cb(out)
	end)
end

function M.close()
	local state = h
	if not state then
		return
	end

	h = nil
	pcall(vim.api.nvim_del_augroup_by_id, state.group)
	if vim.api.nvim_win_is_valid(state.win) then
		vim.api.nvim_win_close(state.win, true)
	end
end

local function host(url)
	return url and (url:match("^%a+://([^/]+)") or url) or nil
end

-- the link under the cursor in the hover, else the one the doc ends with
local function open_link()
	local url = h.more
	if vim.api.nvim_get_current_win() == h.win then
		local row, col = unpack(vim.api.nvim_win_get_cursor(h.win))
		for _, k in ipairs(h.links) do
			if k[1] == row - 1 and col >= k[2] and col < k[3] then
				url = k[4]
			end
		end
	end

	if not url then
		url = h.links[1] and h.links[1][4]
	end

	if url then
		vim.ui.open(url)
	end
end

-- fills the hover's buffer and fits the float around it
local function draw()
	local cfg = config()
	local l = M.layout(h.md, h.facts, cfg.max_width)
	h.links, h.more = l.links, l.more
	vim.bo[h.buf].modifiable = true
	vim.api.nvim_buf_set_lines(h.buf, 0, -1, false, l.lines)
	vim.bo[h.buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(h.buf, ns, 0, -1)
	for _, m in ipairs(l.marks) do
		pcall(vim.api.nvim_buf_set_extmark, h.buf, ns, m[1], m[2], {
			end_row = m[3],
			end_col = m[4],
			hl_group = m[5],
			priority = m[5] == "WayfinderBorder" and 200 or 100,
		})
	end

	local win_cfg = vim.api.nvim_win_get_config(h.win)
	win_cfg.width = l.width
	local keys = require("wayfinder.keys")
	local parts = { { "close", "close" } }
	if l.more or #l.links > 0 then
		parts[#parts + 1] = { "link", host(l.more or l.links[1][4]) }
	end

	local hint = keys.hint("hover", parts)
	if hint ~= "" then
		win_cfg.footer, win_cfg.footer_pos = hint, "right"
	end

	win_cfg.title, win_cfg.title_pos = h.title, "left"
	vim.api.nvim_win_set_config(h.win, win_cfg)
	local rows = vim.api.nvim_win_text_height(h.win, {}).all
	vim.api.nvim_win_set_height(h.win, math.max(math.min(rows, cfg.max_height), 1))
end

-- the hover is about the cursor where it was asked: once it moves, the
-- buffer is left or insert begins, the hover goes
local function close_on_leave()
	vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter", "BufLeave" }, {
		group = h.group,
		buffer = h.source_buf,
		callback = function(a)
			if not valid() or vim.api.nvim_get_current_win() == h.win then
				return
			end

			local cur = vim.api.nvim_win_get_cursor(0)
			if a.event == "CursorMoved" and cur[1] == h.cursor[1] and cur[2] == h.cursor[2] then
				return
			end

			M.close()
		end,
	})
end

-- the hover again while it is open: into it, to scroll, search, copy;
-- leaving it closes it
local function enter()
	vim.api.nvim_clear_autocmds({ group = h.group })
	vim.api.nvim_set_current_win(h.win)
	vim.api.nvim_create_autocmd("WinLeave", {
		group = h.group,
		buffer = h.buf,
		callback = function()
			vim.schedule(M.close)
		end,
	})
end

--- Shows the hover of the symbol under the cursor; when it is shown
--- already, goes into it.
---@param opts? { on_open?: fun(win: integer) } on_open gets the float once its facts are in (for tests)
function M.open(opts)
	opts = opts or {}
	if valid() then
		if vim.api.nvim_get_current_win() ~= h.win then
			enter()
		end

		return
	end

	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_get_current_buf()
	local cursor = vim.api.nvim_win_get_cursor(win)
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local name = vim.fn.expand("<cword>")
	local lsp = require("wayfinder.lsp")
	local function still_here()
		local now = vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_cursor(win) or {}
		return vim.api.nvim_get_current_win() == win
			and vim.api.nvim_buf_get_changedtick(buf) == tick
			and now[1] == cursor[1]
			and now[2] == cursor[2]
	end

	lsp.request(buf, win, "textDocument/hover", function(answers, err)
		if not answers then
			return notify(err, vim.log.levels.WARN)
		end

		local parts = {}
		for _, a in ipairs(answers) do
			local md = vim.trim(markdown(a.result.contents or ""))
			if md ~= "" then
				parts[#parts + 1] = md
			end
		end

		if #parts == 0 then
			return notify("nothing known about this")
		end

		if not still_here() then
			return -- the cursor has moved on
		end

		M.close()
		local cfg = config()
		local hbuf = vim.api.nvim_create_buf(false, true)
		vim.bo[hbuf].bufhidden = "wipe"
		vim.bo[hbuf].filetype = "wayfinder"
		local float = vim.lsp.util.make_floating_popup_options(40, 1, { border = lsp.border() })
		float.zindex = 60
		local hwin = vim.api.nvim_open_win(hbuf, false, float)
		vim.wo[hwin].wrap = true
		vim.wo[hwin].linebreak = true
		vim.wo[hwin].breakindent = true
		vim.wo[hwin].winhighlight = "FloatBorder:WayfinderBorder,FloatTitle:WayfinderPath"
		h = {
			win = hwin,
			buf = hbuf,
			source = win,
			source_buf = buf,
			cursor = cursor,
			md = table.concat(parts, "\n\n---\n\n"),
			title = name ~= "" and (" " .. name .. " ") or nil,
			group = vim.api.nvim_create_augroup("wayfinder_hover", { clear = true }),
			links = {},
		}
		require("wayfinder.keys").bind(hbuf, "hover", { close = M.close, link = open_link })
		draw()
		vim.schedule(function()
			if valid() then
				close_on_leave()
			end
		end)

		-- where it is declared, for the title; for Go, what wayfinder knows
		local state = h
		local root = vim.bo[buf].filetype == "go" and vim.fs.root(buf, "go.mod") or nil
		lsp.locations(buf, win, "textDocument/definition", function(items)
			local def = items and items[1]
			if h ~= state or not valid() then
				return
			end

			if def then
				h.title = (" %s · %s "):format(name, lsp.short_path(def.file))
				draw()
			end

			if not (def and root) then
				return opts.on_open and opts.on_open(h.win)
			end

			facts(def, root, function(fs)
				if h ~= state or not valid() then
					return
				end

				h.facts = fs
				draw()
				if opts.on_open then
					opts.on_open(h.win)
				end
			end)
		end)
	end)
end

--- The hover's window, or nil (for tests).
function M.win()
	return valid() and h.win or nil
end

return M
