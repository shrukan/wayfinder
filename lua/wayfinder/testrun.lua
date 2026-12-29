-- Runs the tests an impact view's changes reach (wayfinder-go tests --run)
-- and shows how they went in the view: passed or failed on each test, and
-- the failures as a group of their own, each at the line that failed.
local M = {}

local results = { pass = "passed", fail = "failed", skip = "skipped" }
local badges = { passed = true, failed = true, skipped = true }

local function notify(msg, level)
	vim.notify("wayfinder: " .. msg, level or vim.log.levels.INFO)
end

-- the failures as entries: what was said first beside the test, all of it
-- on K
local function failures(doc)
	local out = {}
	for _, f in ipairs(doc.run.failures) do
		local first
		for l in f.output:gmatch("[^\n]+") do
			first = first or vim.trim(l)
		end

		out[#out + 1] = {
			label = f.test or (f.package .. ": did not build or stopped"),
			kind = "failure",
			badges = f.test and { f.package } or nil,
			detail = first,
			doc = f.output,
			loc = f.file and { file = doc.root .. "/" .. f.file, line = f.line, col = 1 } or nil,
		}
	end

	return out
end

local function summary(run)
	local parts = {}
	for _, p in ipairs({ { run.passed, "passed" }, { run.failed, "failed" }, { run.skipped, "skipped" } }) do
		if p[1] > 0 then
			parts[#parts + 1] = p[1] .. " " .. p[2]
		end
	end

	return #parts > 0 and table.concat(parts, ", ") or "no test ran"
end

-- notes the results in the viewer's tree
local function show(v, doc)
	local by_loc = {}
	for _, t in ipairs(doc.tests) do
		by_loc[doc.root .. "/" .. t.file .. ":" .. t.line] = results[t.result]
	end

	for _, node in ipairs(v.all_nodes()) do
		local item = node.item
		if item.loc and item.badges and vim.tbl_contains(item.badges, "test") then
			item.badges = vim.tbl_filter(function(b)
				return not badges[b]
			end, item.badges)
			local res = by_loc[item.loc.file .. ":" .. item.loc.line]
			if res then
				table.insert(item.badges, 1, res)
			end
		end
	end

	-- before the group changes: nui then draws again only where an entry went
	v.tree:render()
	local failed = failures(doc)
	v.set_group(
		"failures",
		#failed > 0 and { label = ("failures (%d)"):format(#failed), kind = "failures", children = failed } or nil
	)
end

--- Runs the tests the changes of v, an impact view, reach.
---@param v table the viewer
---@param bin string
---@param root string the module's
function M.run(v, bin, root)
	if not v.run or v.run.view ~= "impact" then
		return notify("tests are run from the impact view (:Wayfinder impact)")
	end

	if v.testing then
		return notify("the tests are still running")
	end

	local cmd = { bin, "tests", "-C", root, "--run" }
	local ref = v.run.opts.target
	if ref and ref ~= "" then
		cmd[#cmd + 1] = ref
	end

	notify("running the tests these changes reach…")
	v.testing = vim.system(
		cmd,
		{ text = true },
		vim.schedule_wrap(function(res)
			v.testing = nil
			-- closed before they were done
			if v.is_closed() then
				return
			end

			-- 1 with a document is a test that failed, without one an error
			local ok, doc = pcall(vim.json.decode, res.stdout or "", { luanil = { object = true, array = true } })
			if not ok or type(doc) ~= "table" or not doc.run then
				local err = vim.trim(res.stderr or "")
				return notify(err ~= "" and err or ("tests exited with " .. res.code), vim.log.levels.ERROR)
			end

			if #doc.tests == 0 then
				return notify(doc.full_suite or "no test found that reaches these changes", vim.log.levels.WARN)
			end

			show(v, doc)
			local failed = #doc.run.failures
			notify(
				"tests: " .. summary(doc.run) .. (failed > 0 and doc.run.failed == 0 and ", a package failed" or ""),
				failed > 0 and vim.log.levels.ERROR or nil
			)
			if doc.full_suite then
				notify(doc.full_suite, vim.log.levels.WARN)
			end
		end)
	)
end

--- Stops the run of a view that closes.
function M.stop(v)
	if v.testing then
		v.testing:kill("sigint")
	end
end

return M
