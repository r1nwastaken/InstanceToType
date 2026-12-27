--!nocheck
-- Run from the project folder with: lune run tests/converter.luau
local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local Converter = require("../src/Converter")
local helpers = require("./helpers")

local expect, make = helpers.expect, helpers.make

local samples = {}
local function check(label, instances, changes, expected, duplicateCount)
	local options = helpers.options(changes)
	local result = Converter.convert(instances, options)
	table.insert(samples, `do\n{string.gsub(result.code, "export type", "type")}\nend`)

	-- The limit has to be exact, whether or not the conversion may give up early.
	local length = utf8.len(result.code)
	for _, stop in { true, false } do
		for _, limit in { length, length - 1 } do
			options.maxCharacters = limit
			options.stopWhenTooLong = stop
			local limited = Converter.convert(instances, options)
			if limited.tooLong ~= (limit < length) or (not limited.tooLong and limited.code ~= result.code) then
				helpers.fail(`{label}: wrong result at a limit of {limit} with {length} characters`)
			end
		end
	end
	expect(label, result.code, expected)
	if #result.duplicates ~= (duplicateCount or 0) then
		helpers.fail(`{label}: {#result.duplicates} duplicate messages`)
	end
	return result
end

local function car(name, spoiler, bodyClass)
	local engine = make("Folder", "Engine", { make("Sound", "StartSound") })
	engine:SetAttribute("Power", 300)
	local object = make("Model", name, { make(bodyClass or "MeshPart", "Body"), engine })
	if spoiler then
		make("Folder", "Spoiler", { make("Part", "Wing") }).Parent = object
	end
	object:SetAttribute("Speed", 10)
	return object
end

check(
	"nested",
	{ car("Car") },
	{},
	[[
export type Car = Model & {
	Body: MeshPart,
	Engine: Folder & {
		StartSound: Sound,
	},
}]]
)

check("no export", { make("Part", "Baseplate") }, { useExport = false }, "type Baseplate = Part")

check(
	"split",
	{ car("Car") },
	{ splitNestedTypes = true },
	[[
export type CarEngine = Folder & {
	StartSound: Sound,
}

export type Car = Model & {
	Body: MeshPart,
	Engine: CarEngine,
}]]
)

check(
	"merge",
	{ car("Car1", true), car("Car2", false, "Part") },
	{},
	[[
export type Car = Model & {
	Body: BasePart,
	Engine: Folder & {
		StartSound: Sound,
	},
	Spoiler: (Folder & {
		Wing: Part,
	})?,
}]]
)

check(
	"merge and split",
	{ car("Car1", true), car("Car2") },
	{ splitNestedTypes = true },
	[[
export type CarEngine = Folder & {
	StartSound: Sound,
}

export type CarSpoiler = Folder & {
	Wing: Part,
}

export type Car = Model & {
	Body: MeshPart,
	Engine: CarEngine,
	Spoiler: CarSpoiler?,
}]]
)

check(
	"attributes",
	{ car("Car") },
	{ includeAttributes = true },
	[[
export type Car = Model & {
	Body: MeshPart,
	Engine: Folder & {
		StartSound: Sound,
	},
}

export type CarAttributes = {
	Speed: number,
}

export type CarEngineAttributes = {
	Power: number,
}]]
)

local a, b = make("Part", "Coin1"), make("Part", "Coin2")
a:SetAttribute("Value", 1)
a:SetAttribute("Tint", roblox.Color3.new(1, 0, 0))
a:SetAttribute("Mixed", 1)
b:SetAttribute("Value", 1)
b:SetAttribute("Mixed", "x")
check(
	"merged attributes",
	{ a, b },
	{ includeAttributes = true },
	[[
export type Coin = Part

export type CoinAttributes = {
	Mixed: number | string,
	Tint: Color3?,
	Value: number,
}]]
)

check(
	"odd names",
	{
		make("Frame", "Frame", {
			make("Frame", "Size"),
			make("Part", "Left Door"),
			make("Part", "end"),
			make("Part", "read"),
			make("Part", 'a"b\\c'),
			make("Part", "1st"),
			make("Part", "Дверь"),
		}),
	},
	{},
	[[
export type FrameType = Frame & {
	["1st"]: Part,
	["Left Door"]: Part,
	Size: Frame,
	["a\"b\\c"]: Part,
	["end"]: Part,
	read: Part,
	["Дверь"]: Part,
}]]
)

local duplicates = check(
	"duplicates",
	{
		make("Model", "Car", {
			make("Part", "Wheel"),
			make("MeshPart", "Wheel"),
			make("Part", "Wheel"),
		}),
	},
	{},
	[[
export type Car = Model & {
	Wheel: Part,
}]],
	1
)
print("     " .. duplicates.duplicates[1])

check("non-Latin root", { make("Model", "Машина") }, {}, "export type ModelType = Model")
check(
	"split name clash",
	{
		make("Folder", "Doors", {
			make("Folder", "Left Door", { make("Part", "A") }),
			make("Folder", "LeftDoor", { make("Part", "B") }),
		}),
	},
	{ splitNestedTypes = true },
	[[
export type DoorsLeftDoor = Folder & {
	A: Part,
}

export type DoorsLeftDoor2 = Folder & {
	B: Part,
}

export type Doors = Folder & {
	["Left Door"]: DoorsLeftDoor,
	LeftDoor: DoorsLeftDoor2,
}]]
)
check("unrelated classes", { make("Part", "Thing"), make("Sound", "Other") }, {}, "export type Thing = Instance")

for case, expected in
	{
		PascalCase = "BlockbenchExport",
		camelCase = "blockbenchExport",
		snake_case = "blockbench_export",
		UPPER_SNAKE_CASE = "BLOCKBENCH_EXPORT",
		lowercase = "blockbenchexport",
	}
do
	for _, name in { "BlockbenchExport", "blockbench_export", "blockbench-export", "Blockbench Export" } do
		check(`{case} from {name}`, { make("Part", name) }, { nameCase = case }, `export type {expected} = Part`)
	end
end

local snake = check(
	"snake_case everything",
	{ car("RaceCar") },
	{ nameCase = "snake_case", includeAttributes = true, splitNestedTypes = true },
	[[
export type RaceCarEngine = Folder & {
	StartSound: Sound,
}

export type race_car = Model & {
	Body: MeshPart,
	Engine: RaceCarEngine,
}

export type race_car_attributes = {
	Speed: number,
}

export type race_car_engine_attributes = {
	Power: number,
}]]
)
expect("snake_case module name", snake.moduleName, "race_car_type")

check(
	"acronym",
	{ make("Part", "HTTPServer2Main") },
	{ nameCase = "snake_case" },
	"export type http_server2_main = Part"
)
-- Classes that Roblox adds later aren't in ClassData, and a new object is named after its class.
local ClassData = require("../src/ClassData")
local audioParent = ClassData.AudioPlayer
ClassData.AudioPlayer = nil
local newClass = check(
	"new class: the type doesn't refer to itself",
	{ make("AudioPlayer", "AudioPlayer", { make("Folder", "A") }) },
	{},
	"export type AudioPlayerType = AudioPlayer & {\n\tA: Folder,\n}"
)
expect("new class: module name", newClass.moduleName, "AudioPlayerType")
check(
	"new class: only a child has it",
	{ make("Folder", "AudioPlayer", { make("AudioPlayer", "Music") }) },
	{},
	"export type AudioPlayerType = Folder & {\n\tMusic: AudioPlayer,\n}"
)
check(
	"new class: split type",
	{ make("Folder", "Audio", { make("AudioPlayer", "Player", { make("Folder", "A") }) }) },
	{ splitNestedTypes = true },
	"export type AudioPlayerType = AudioPlayer & {\n\tA: Folder,\n}\n\n"
		.. "export type Audio = Folder & {\n\tPlayer: AudioPlayerType,\n}"
)
check("new class: other names stay", { make("AudioPlayer", "Music") }, {}, "export type Music = AudioPlayer")
ClassData.AudioPlayer = audioParent

check("keyword", { make("Part", "End") }, { nameCase = "snake_case" }, "export type end_type = Part")
check("built-in type", { make("Part", "String") }, { nameCase = "lowercase" }, "export type stringtype = Part")
check("leading digit", { make("Part", "2 Cars") }, { nameCase = "snake_case" }, "export type _2_cars = Part")
check(
	"class name in snake_case",
	{ make("Frame", "Frame") },
	{ nameCase = "snake_case" },
	"export type frame_type = Frame"
)

local function cyrillic()
	return make("Model", "Машина", { make("Folder", "Дверь", { make("Part", "Ручка") }) })
end
local root = check(
	"nameless root",
	{ cyrillic() },
	{},
	[[
export type ModelType = Model & {
	["Дверь"]: Folder & {
		["Ручка"]: Part,
	},
}]]
)
expect("nameless root messages", #root.unnameable, 1)
print("     " .. root.unnameable[1])
local nested = Converter.convert(
	{ cyrillic() },
	helpers.options({ includeAttributes = true, splitNestedTypes = true, optionalComments = true })
)
expect("nameless split messages", #nested.unnameable, 2)
expect("Latin names give no message", #snake.unnameable, 0)
for case, expected in
	{
		PascalCase = "ModelType",
		camelCase = "modelType",
		snake_case = "model_type",
		UPPER_SNAKE_CASE = "MODEL_TYPE",
		lowercase = "modeltype",
	}
do
	local result = check(
		`nameless in {case}`,
		{ make("Model", "Машина") },
		{ nameCase = case },
		`export type {expected} = Model`
	)
	expect(`nameless module in {case}`, result.moduleName, expected)
end

-- Comments that say which selected objects lack something.
local function commentCars()
	local cars = {
		make(
			"Model",
			"Car1",
			{ make("Folder", "Body", { make("Part", "Door") }), make("Folder", "Spoiler", { make("Part", "Wing") }) }
		),
		make("Model", "Car2", { make("Folder", "Body") }),
		make("Model", "Car3"),
	}
	cars[1]:SetAttribute("Speed", 10)
	cars[3]:SetAttribute("Speed", 10)
	return cars
end
check(
	"comments name the selected object",
	commentCars(),
	{ optionalComments = true, includeAttributes = true },
	[[
export type Car = Model & {
	Body: (Folder & {
		Door: Part?, -- missing in Car2
	})?, -- missing in Car3
	Spoiler: (Folder & {
		Wing: Part,
	})?, -- missing in Car2, Car3
}

export type CarAttributes = {
	Speed: number?, -- missing in Car2
}]]
)
check(
	"comments with split types",
	commentCars(),
	{ optionalComments = true, splitNestedTypes = true },
	[[
export type CarBody = Folder & {
	Door: Part?, -- missing in Car2
}

export type CarSpoiler = Folder & {
	Wing: Part,
}

export type Car = Model & {
	Body: CarBody?, -- missing in Car3
	Spoiler: CarSpoiler?, -- missing in Car2, Car3
}]]
)
check(
	"no comments for one object",
	{ commentCars()[2] },
	{ optionalComments = true },
	"export type Car2 = Model & {\n\tBody: Folder,\n}"
)

local many = { make("Model", "Car1", { make("Part", "Wing") }) }
for index = 2, 6 do
	table.insert(many, make("Model", "Car" .. index))
end
check(
	"long comments are shortened",
	many,
	{ optionalComments = true },
	"export type Car = Model & {\n\tWing: Part?, -- missing in Car2, Car3, Car4 and 2 more\n}"
)

local sameNames = { make("Model", "Car", { make("Part", "Wing") }), make("Model", "Car") }
check(
	"same names are counted",
	sameNames,
	{ optionalComments = true },
	"export type Car = Model & {\n\tWing: Part?, -- missing in 1 of 2\n}"
)
make("Folder", "Red", { sameNames[1] })
make("Folder", "Blue", { sameNames[2] })
check(
	"same names use their full path",
	sameNames,
	{ optionalComments = true },
	"export type Car = Model & {\n\tWing: Part?, -- missing in Blue.Car\n}"
)
check(
	"line breaks can't leave the comment",
	{ make("Model", "A", { make("Part", "Wing") }), make("Model", "B\nC") },
	{ optionalComments = true },
	"export type A = Model & {\n\tWing: Part?, -- missing in B C\n}"
)

local big = make("Folder", "Big")
for i = 1, 10000 do
	make("Part", "Item" .. i).Parent = make("Folder", "Group" .. i)
	local group = make("Folder", "Group" .. i, { make("Part", "Item") })
	group.Parent = big
end
local started = os.clock()
local bigResult = Converter.convert({ big }, helpers.options({ includeAttributes = true, optionalComments = true }))
print(string.format("     20,000 objects: %.2fs, %d characters", os.clock() - started, #bigResult.code))

if process.args[1] then
	fs.writeFile(process.args[1], "--!strict\n" .. table.concat(samples, "\n"))
end
started = os.clock()
local stopped = Converter.convert(
	{ big },
	helpers.options({ includeAttributes = true, optionalComments = true, maxCharacters = 1000, stopWhenTooLong = true })
)
expect("gives up early", stopped.tooLong and stopped.code, "")
print(string.format("     gave up after %.3fs", os.clock() - started))

helpers.finish()
