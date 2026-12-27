--!nocheck
-- Thousands of random objects and settings. Run from the project folder with: lune run tests/fuzz.luau
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local Converter = require("../src/Converter")
local helpers = require("./helpers")

math.randomseed(20261217)
local function pick(list)
	return list[math.random(#list)]
end

local NAMES = {
	"Car",
	"car",
	"Left Door",
	"LeftDoor",
	"left_door",
	"",
	" ",
	"_",
	"__",
	"1",
	"2 Cars",
	"end",
	"End",
	"Type",
	"type",
	"Size",
	"Name",
	"Parent",
	"Frame",
	"Part",
	"Model",
	"string",
	"String",
	"nil",
	"read",
	"write",
	"Машина",
	"Дверь",
	"日本語",
	'a"b',
	"a\\b",
	"a\nb",
	"a\tb1",
	"\127",
	"]]",
	"`{x}`",
	"%d%s",
	"a-b",
	"Attributes",
	"Car Attributes",
	"Vector",
	"Vector 3",
	"C Frame",
	"CFrame",
	"Any",
	"Export",
	"Typeof",
	"Integer",
	"é",
	"Self",
	"Continue",
	"Car2",
	"Car 2",
}
local CLASSES = { "Part", "MeshPart", "Folder", "Model", "Frame", "TextLabel", "Sound", "ModuleScript", "StringValue" }
local CASES = { "PascalCase", "camelCase", "snake_case", "UPPER_SNAKE_CASE", "lowercase" }
local VALUES = { 1, "x", true, roblox.Vector3.new(), roblox.Color3.new(), roblox.UDim2.new(), roblox.CFrame.new() }

local function grow(depth)
	local object = roblox.Instance.new(pick(CLASSES))
	object.Name = pick(NAMES)
	for _ = 1, math.random(0, 2) do
		object:SetAttribute(pick({ "Speed", "Max_Speed", "A1", "end", "type" }), pick(VALUES))
	end
	if depth > 0 then
		for _ = 1, math.random(0, 5) do
			grow(depth - 1).Parent = object
		end
	end
	return object
end

local samples = {}
for round = 1, 4000 do
	local selected = {}
	for _ = 1, pick({ 1, 1, 2, 3 }) do
		table.insert(selected, grow(3))
	end
	local options = helpers.options({
		nameCase = pick(CASES),
		includeAttributes = math.random() < 0.5,
		splitNestedTypes = math.random() < 0.5,
		useExport = math.random() < 0.5,
		optionalComments = math.random() < 0.5,
	})
	local function fail(reason, detail)
		helpers.fail(`round {round}: {reason}\n{detail}`)
	end

	local ok, result = pcall(Converter.convert, selected, options)
	if not ok then
		fail("threw", result)
		continue
	end
	local compiled, problem = pcall(luau.compile, result.code .. "\nreturn nil")
	if not compiled then
		fail("not valid Luau", `{problem}\n{result.code}`)
	end

	local seen = {}
	for name in string.gmatch("\n" .. result.code, "\n[export ]*type ([%w_]+) =") do
		if seen[name] then
			fail("type declared twice", result.code)
		end
		seen[name] = true
	end
	if not seen[result.typeName] then
		fail("top type missing", result.code)
	end
	if Converter.convert(selected, options).code ~= result.code then
		fail("not the same twice", result.code)
	end

	if options.optionalComments then
		options.optionalComments = false
		local plain = Converter.convert(selected, options).code
		options.optionalComments = true
		if string.gsub(result.code, " %-%- missing in [^\n]*", "") ~= plain then
			fail("comments changed the type", result.code)
		end
	end

	local length = utf8.len(result.code) or #result.code
	for _, limit in { length, length - 1, math.random(length) } do
		options.maxCharacters = limit
		options.stopWhenTooLong = true
		local limited = Converter.convert(selected, options)
		if limited.tooLong ~= (limit < length) then
			fail("wrong at a limit", `{limit} of {length}\n{result.code}`)
		elseif not limited.tooLong and limited.code ~= result.code then
			fail("limit changed the code", result.code)
		end
	end
	if round % 10 == 0 then
		table.insert(samples, result.code)
	end
end
if process.args[1] then
	for index, code in samples do
		fs.writeFile(`{process.args[1]}/fuzz{index}.luau`, `--!strict\n{code}\nreturn nil\n`)
	end
end
helpers.finish()
