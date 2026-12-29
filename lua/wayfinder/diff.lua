-- What changed in the files an impact view shows: the lines that are new
-- are highlighted in the file itself, which stays an ordinary buffer, and
-- the lines they replace stand above them.
local M = {}

local ns = vim.api.nvim_create_namespace("wayfinder_diff")
-- vim.diff moved in Neovim 0.12
local diff = vim.text and vim.text.diff or vim.diff

-- the directory of file that is still there, and file from it
local function split(file)
	local dir = vim.fs.dirname(file)
	while vim.fn.isdirectory(dir) == 0 and dir ~= vim.fs.dirname(dir) do
		dir = vim.fs.dirname(dir)
	end

	return dir, vim.fs.relpath and vim.fs.relpath(dir, file) or file:sub(#dir + 2)
end

-- text as a line of a window shows it, cut into rows as wide as the window
local function rows(text, width, tabstop)
	local out, row, col = {}, {}, 0
	for _, char in ipairs(vim.fn.split(text, "\\zs")) do
		if char == "\t" then
			char = (" "):rep(tabstop - col % tabstop)
		end

		local w = vim.fn.strdisplaywidth(char)
		if col + w > width and col > 0 then
			out[#out + 1] = table.concat(row) .. (" "):rep(width - col)
			row, col = {}, 0
		end

		row[#row + 1] = char
		col = col + w
	end

	out[#out + 1] = table.concat(row) .. (" "):rep(math.max(width - col, 0))
	return out
end

--- The changes since the commit base, for one viewer.
function M.new(base)
	local d = { on = true }
	local old = {} -- file → its lines at base; none for a file that is new
	local marked = {}

	--- Calls cb(lines) with file as it was: at once when it is known.
	function d.old(file, cb)
		if old[file] then
			return cb(old[file])
		end

		local dir, rel = split(file)
		vim.system(
			{ "git", "show", base .. ":./" .. rel },
			{ cwd = dir, text = true },
			vim.schedule_wrap(function(res)
				-- base is a commit git named, so what it cannot show is not in it
				local text = res.code == 0 and (res.stdout or "") or ""
				old[file] = text == "" and {} or vim.split((text:gsub("\n$", "")), "\n")
				cb(old[file])
			end)
		)
	end

	--- Shows in buf, which win shows, what changed in it; before must hold
	--- the lines d.old gave.
	function d.mark(buf, win, before)
		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		marked[buf] = true
		if not d.on then
			return
		end

		local info = vim.fn.getwininfo(win)[1]
		local width = math.max(info and info.width - info.textoff or 80, 20)
		local now = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		local function text(lines)
			return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
		end

		local hunks =
			diff(text(before), text(now), { result_type = "indices", algorithm = "histogram", linematch = 60 })
		for _, hunk in ipairs(hunks) do
			local from, gone, to, new = unpack(hunk)
			for l = to, to + new - 1 do
				vim.api.nvim_buf_set_extmark(buf, ns, l - 1, 0, { line_hl_group = "WayfinderDiffNew" })
			end

			local lines = {}
			for l = from, from + gone - 1 do
				for _, row in ipairs(rows(before[l], width, vim.bo[buf].tabstop)) do
					lines[#lines + 1] = { { row, "WayfinderDiffOld" } }
				end
			end

			if #lines > 0 then
				-- lines only removed: to is the line before them, 0 at the top
				local above = new > 0 or to == 0
				vim.api.nvim_buf_set_extmark(buf, ns, math.max(to - 1, 0), 0, {
					virt_lines = lines,
					virt_lines_above = above,
				})
			end
		end
	end

	--- Shows in buf, a scratch buffer, the file a deleted declaration was in,
	--- its lines marked.
	function d.mark_deleted(buf, at, before)
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, before)
		vim.bo[buf].modifiable = false
		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		for l = at.line, math.min(at["end"], #before) do
			vim.api.nvim_buf_set_extmark(buf, ns, l - 1, 0, { line_hl_group = "WayfinderDiffOld" })
		end
	end

	--- Takes the marks off every file again.
	function d.clear()
		for buf in pairs(marked) do
			if vim.api.nvim_buf_is_valid(buf) then
				vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
			end
		end

		marked = {}
	end

	return d
end

M.ns = ns

return M
