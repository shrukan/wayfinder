-- Go: its packages, the functions lines are in (by gofmt's layout), its
-- tests, and what wayfinder-go knows of a declaration.
local M = { name = "go" }

function M.match(file)
	return file:match("%.go$") ~= nil
end

function M.root(file)
	return vim.fs.root(file, "go.mod")
end

-- the package's directory from the module root ("." for the root's)
function M.group(file, root)
	local dir = vim.fs.dirname(file)
	if root and vim.startswith(dir .. "/", root .. "/") then
		local rel = dir:sub(#root + 2)
		return rel ~= "" and rel or "."
	end

	return vim.fn.fnamemodify(dir, ":~")
end

-- the function line is in: the nearest declaration above it, unless a
-- closing } at the start of a line comes first; methods as (T).Name
function M.enclosing(read, file, line)
	for i = line, math.max(line - 2000, 1), -1 do
		local text = read(file, i)
		-- func (r *T) Name( and func Name(: where the name starts
		local head, recv, name = text:match("^(func%s*(%b())%s*)([%w_]+)")
		if not name then
			head, name = text:match("^(func%s+)([%w_]+)")
		end

		if name then
			local label = name
			if recv then
				local typ = recv:match("([%w_]+)%s*%)$") or recv:match("([%w_]+)%[") or "?"
				label = "(" .. typ .. ")." .. name
			end

			return { name = label, line = i, col = #head + 1 }
		end

		if i ~= line and text:match("^}") then
			return nil
		end
	end
end

function M.is_test(file)
	return file:match("_test%.go$") ~= nil
end

function M.facts(locs, root, cb)
	require("wayfinder.cli").facts(require("wayfinder").config.bin, locs, root, cb)
end

-- wayfinder-go reads its functions: signatures, objects, doc comments
M.analyzed = true

-- gopls has the call hierarchy the viewer opens functions with
M.callable = true

return M
