--!nocheck
-- Builds the Studio test scene outside Studio and prints what each conversion gives.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Converter = require("../src/Converter")
local helpers = require("./helpers")

local storage = roblox.Instance.new("Folder")
luau.load(fs.readFile("tests/studio-scene.luau"), {
	environment = {
		Instance = roblox.Instance,
		game = {
			GetService = function()
				return storage
			end,
		},
	},
})()

local root = storage:FindFirstChild("InstanceToTypeTest")
local function show(names, options)
	local instances = {}
	for _, name in names do
		table.insert(instances, root:FindFirstChild(name))
	end
	local result = Converter.convert(instances, helpers.options(options))
	print(
		`=== {table.concat(names, " + ")} ({#result.code} characters{if result.tooLong then ", too long" else ""}, module {result.moduleName})`
	)
	print(string.sub(result.code, 1, 600))
	for _, message in result.duplicates do
		print("! " .. message)
	end
	for _, message in result.unnameable do
		print("! " .. message)
	end
end

show({ "Car1" }, {})
show({ "Car1", "Car2" }, {})
show({ "Car1", "Car2" }, { includeAttributes = true, splitNestedTypes = true })
show({ "BlockbenchExport" }, { useExport = false })
for _, case in { "PascalCase", "camelCase", "snake_case", "UPPER_SNAKE_CASE", "lowercase" } do
	show({ "BlockbenchExport" }, { nameCase = case, includeAttributes = true })
end
show({ "Wheels" }, {})
show({ "Машина" }, {})
show({ "Frame" }, {})
show({ "Huge" }, {})
