--!nocheck
-- Measures how fast objects are converted, and how fast the window with the code reacts.
-- Takes about 50 seconds in Studio.
--
-- Outside Studio: lune run tests/benchmark.luau
-- Inside Studio:  put InstanceToType.rbxm in ServerStorage, then paste this file into the Command Bar.
--                 These are the times users get, because Lune has its own version of instances.
--                 The window is only measured here, because Lune has no user interface.
local inStudio = game ~= nil
local Instance = if inStudio then Instance else require("@lune/roblox").Instance
local task = if inStudio then task else require("@lune/task")
local Converter = if inStudio
	then require(game:GetService("ServerStorage").InstanceToType.Converter)
	else require("../src/Converter")

local SECONDS_PER_CASE = 1.5
local MIN_RUNS = 5

local function make(className, name, parent)
	local object = Instance.new(className)
	object.Name = name
	object:SetAttribute("Speed", 10)
	object.Parent = parent
	return object
end

-- One object with `count` objects in total: folders with 9 parts each.
local function makeMap(count)
	local map = make("Model", "Map")
	local folder
	for index = 1, count - 1 do
		if index % 10 == 1 then
			folder = make("Folder", `Group{index}`, map)
		else
			make("Part", `Part{index % 10}`, folder)
		end
	end
	return map
end

-- Cars of 20 objects each. Every second one has no Spoiler, so there is something to mark with "?".
local function makeCars(count)
	local cars = {}
	for index = 1, count do
		local car = make("Model", `Car{index}`)
		local body = make("Folder", "Body", car)
		for part = 1, 17 do
			make("Part", `Part{part}`, body)
		end
		make("Part", if index % 2 == 0 then "Spoiler" else "Roof", car)
		table.insert(cars, car)
	end
	return cars
end

-- Returns the middle time of many runs, so a single slow or lucky one changes nothing. `prepare` runs
-- before each one and isn't timed.
local function time(callback, prepare)
	local times = {}
	local started = os.clock()
	while #times < MIN_RUNS or os.clock() - started < SECONDS_PER_CASE do
		if prepare then
			prepare()
		end
		local runStarted = os.clock()
		callback()
		table.insert(times, os.clock() - runStarted)
		-- Keeps Studio from freezing or stopping the script.
		task.wait()
	end
	table.sort(times)
	return times[math.ceil(#times / 2)], #times
end

local function convert(instances, changes)
	local options = {
		nameCase = "PascalCase",
		includeAttributes = false,
		splitNestedTypes = false,
		useExport = true,
		optionalComments = true,
		maxCharacters = 1e9,
		stopWhenTooLong = false,
	}
	for name, value in changes or {} do
		options[name] = value
	end

	return Converter.convert(instances, options)
end

local function measure(label, objectCount, instances, changes)
	local result = convert(instances, changes) -- Warm-up
	local middle, runs = time(function()
		result = convert(instances, changes)
	end)
	print(
		string.format(
			"%-34s %10.3f ms %12.0f objects/s %9d characters %5d runs",
			label,
			middle * 1000,
			objectCount / middle,
			#result.code,
			runs
		)
	)
end

print("One object, by the number of objects inside")
for _, count in { 100, 1000, 10000, 50000 } do
	measure(`{count} objects`, count, { makeMap(count) })
end

print("\nSimilar objects merged into one type, 20 objects each")
for _, count in { 2, 10, 100, 1000 } do
	measure(`{count} cars`, count * 20, makeCars(count))
end

print("\nWhat settings cost, with 10000 objects")
local map = { makeMap(10000) }
measure("Default settings", 10000, map)
measure("Include attributes", 10000, map, { includeAttributes = true })
measure("Split nested types", 10000, map, { splitNestedTypes = true })
measure("Both", 10000, map, { includeAttributes = true, splitNestedTypes = true })

if not inStudio then
	print("\nThe window is only measured in Studio")
	return
end

local plugin = game:GetService("ServerStorage").InstanceToType
local CodeView = require(plugin.CodeView)
local SearchBar = require(plugin.SearchBar)

-- The real window needs a plugin, so this is a ScreenGui with an area of the same size.
local screen = Instance.new("ScreenGui")
screen.Name = "InstanceToTypeBenchmark"
screen.Parent = game:GetService("CoreGui")
local area = Instance.new("Frame")
area.Size = UDim2.fromOffset(520, 420)
area.Parent = screen
local view = CodeView.new(screen, area)
view.root.Size = UDim2.fromScale(1, 1)
local searchBar = SearchBar.new(view)

local function measureWindow(label, callback, prepare)
	callback() -- Warm-up
	local middle, runs = time(callback, prepare)
	print(string.format("%-34s %10.3f ms %5d runs", label, middle * 1000, runs))
end

local function measureSearch(label, text)
	searchBar:close()
	searchBar:open()
	searchBar.field.Text = text
	-- Lets the search that typing starts finish first.
	task.wait(0.3)
	measureWindow(label, function()
		searchBar:search()
	end)
end

-- Protected, so an error doesn't leave the window on screen.
local ok, problem = pcall(function()
	-- The last one is too long for one TextBox, so it is copied in parts.
	for _, count in { 1000, 10000, 50000 } do
		local code = convert({ makeMap(count) }, { splitNestedTypes = true }).code
		print(`\nWindow with the split types of {count} objects, {#code} characters`)

		measureWindow("Open", function()
			view:setCode(code)
			-- Asking for the size makes Studio lay out the text now instead of in the next frame.
			local _ = view.textBox.TextBounds
		end, function()
			view:setCode("")
		end)

		view:setCode(code)
		task.wait()
		assert(#view.rows > 10, "The window has no size, so it draws nothing")
		local page = 0
		local pages = view.scroller.CanvasSize.Y.Offset // 360
		measureWindow("Scroll by a page", function()
			view:render()
		end, function()
			page = page % (pages - 1) + 1
			view.scroller.CanvasPosition = Vector2.new(0, page * 360)
		end)

		measureSearch("Search, many matches", "part")
		measureWindow("Next match", function()
			searchBar:move(1)
		end)
		measureSearch("Search, no matches", "nothing")
		searchBar:close()

		-- The type of the last group, used on the last line of the last type.
		local usage = string.find(code, "[%w_]+,\n}$")
		view:goToDefinition(usage)
		assert(view.jumpStart > 0, "Didn't jump to a type")
		measureWindow("Ctrl+click a type", function()
			view:goToDefinition(usage)
		end)
	end
end)
screen:Destroy()
if not ok then
	error(problem, 0)
end
