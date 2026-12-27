--!nocheck
-- Worst-case shapes. Run from the project folder with: lune run tests/stress.luau
local roblox = require("@lune/roblox")
local Converter = require("../src/Converter")
local helpers = require("./helpers")

local function object(className, name, parent)
	local result = roblox.Instance.new(className)
	result.Name = name
	result.Parent = parent
	return result
end

local function measure(label, root, split)
	local started = os.clock()
	local ok, result = pcall(
		Converter.convert,
		{ root },
		helpers.options({ includeAttributes = true, splitNestedTypes = split, optionalComments = true })
	)
	local seconds = os.clock() - started
	print(
		string.format(
			"%-34s split=%-5s %6.2fs  %s",
			label,
			tostring(split),
			seconds,
			if ok
				then `{#result.code} characters, {#result.duplicates + #result.unnameable} messages`
				else tostring(result)
		)
	)
end

for _, depth in { 500, 1000, 2000 } do
	local root = object("Folder", "Deep")
	local parent = root
	for _ = 1, depth do
		parent = object("Folder", "Inner", parent)
	end
	measure(`{depth} levels deep`, root, false)
	measure(`{depth} levels deep`, root, true)
end

for _, count in { 2000, 4000, 8000 } do
	local root = object("Folder", "Names")
	for index = 1, count do
		local name = string.gsub(tostring(index), "%d", function(digit)
			return utf8.char(0x430 + tonumber(digit))
		end)
		object("Part", "A", object("Folder", name, root))
	end
	measure(`{count} non-Latin names`, root, true)
end

local root = object("Folder", "Duplicates")
for index = 1, 5000 do
	local group = object("Folder", "Group" .. index, root)
	object("Part", "Wheel", group)
	object("Part", "Wheel", group)
end
measure("5000 groups with duplicates", root, false)

-- Deeper than Luau can recurse: has to end in an error the plugin can report, not a crash.
local deepest = object("Folder", "Deepest")
local parent = deepest
for _ = 1, 25000 do
	parent = object("Folder", "In", parent)
end
local ok, problem = pcall(
	Converter.convert,
	{ deepest },
	helpers.options({ optionalComments = true, maxCharacters = 100000, stopWhenTooLong = true })
)
print("25000 levels with Error:", ok, if ok then problem.tooLong else problem)
