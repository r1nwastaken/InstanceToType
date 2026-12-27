--!nocheck
-- Runs the real plugin script against a fake Studio to test stopping, errors and cleanup.
-- Run from the project folder with: lune run tests/plugin.luau
-- The memory checks are slow. To run them side by side, start one process for each with its name:
-- lune run tests/plugin.luau window
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local process = require("@lune/process")
local task = require("@lune/task")
local helpers = require("./helpers")

local expect, make = helpers.expect, helpers.make

local function signal()
	local callbacks = {}
	return {
		callbacks = callbacks,
		Connect = function(_, callback)
			table.insert(callbacks, callback)
		end,
		Fire = function(_, ...)
			for _, callback in table.clone(callbacks) do
				task.spawn(callback, ...)
			end
		end,
	}
end

-- Just enough of an Instance: stores properties, fires change signals, tracks children.
local function fake(className, extra)
	local values = { ClassName = className, Name = className }
	if className == "ScrollingFrame" then
		values.AbsoluteSize, values.AbsolutePosition = roblox.Vector2.new(500, 360), roblox.Vector2.new(0, 0)
		values.CanvasPosition = roblox.Vector2.new(0, 0)
	elseif className == "TextBox" then
		values.CursorPosition, values.SelectionStart = -1, -1
	end
	local children, changed, signals = {}, {}, {}
	local self = newproxy(true)
	local methods = {
		GetPropertyChangedSignal = function(_, name)
			changed[name] = changed[name] or signal()
			return changed[name]
		end,
		GetChildren = function()
			return table.clone(children)
		end,
		IsA = function(_, name)
			return name == className
		end,
		Destroy = function(object)
			object.Parent = nil
			values.Destroyed = true
		end,
		CaptureFocus = function(object)
			values.HasFocus = true
			object.Focused:Fire()
		end,
		IsFocused = function()
			return values.HasFocus == true
		end,
		ReleaseFocus = function(object)
			if values.HasFocus then
				values.HasFocus = false
				object.CursorPosition, object.SelectionStart = -1, -1
				object.FocusLost:Fire(false, nil)
			end
		end,
	}
	for name, value in extra or {} do
		methods[name] = value
	end
	local meta = getmetatable(self)
	meta.__index = function(_, name)
		if methods[name] then
			return methods[name]
		elseif
			name == "Activated"
			or name == "Focused"
			or name == "FocusLost"
			or name == "WindowFocused"
			or name == "WindowFocusReleased"
			or name == "Triggered"
			or name == "InputBegan"
			or name == "Click"
			or name == "Triggered"
		then
			signals[name] = signals[name] or signal()
			return signals[name]
		elseif name == "_children" then
			return children
		end
		return values[name]
	end
	meta.__newindex = function(object, name, value)
		if (name == "Text" or name == "Source") and #value >= 200000 then
			error(`Unable to assign property {name}. Provided string length ({#value}) is too long`)
		end
		if name == "Parent" then
			local old = values.Parent
			if old then
				table.remove(old._children, table.find(old._children, object))
			end
			if value then
				table.insert(value._children, object)
			end
		end
		local before = values[name]
		values[name] = value
		if before ~= value and changed[name] then
			changed[name]:Fire()
		end
	end
	return self
end

local store, output, recordings = {}, {}, {}
local selected = {}
local widgets, buttons, convertCalls, sourceFails = {}, {}, 0, false
local breakConverter = false
local lastResult, watched, kept
local leaky = false

local themeChanged = signal()
local brightness = 0
local studio = {
	Theme = {
		GetColor = function()
			return roblox.Color3.new(brightness, brightness, brightness)
		end,
	},
	ThemeChanged = themeChanged,
}
local lighting = fake("Lighting")
local mouse = roblox.Vector2.new(0, 0)
local heartbeat = {}
local selectionChanged = signal()
local longSources = {}
-- Seconds that the plugin's clock is ahead, and whether writing a long source never finishes.
local clockOffset, sourceHangs = 0, false
local lateWrite
local services = {
	Lighting = lighting,
	Selection = {
		SelectionChanged = selectionChanged,
		Get = function()
			return table.clone(selected)
		end,
		Set = function(_, new)
			selected = new
			selectionChanged:Fire()
		end,
	},
	RunService = {
		Heartbeat = {
			Connect = function(_, callback)
				heartbeat[callback] = true
				return {
					Disconnect = function()
						heartbeat[callback] = nil
					end,
				}
			end,
		},
	},
	TextService = {
		-- 8 pixels for each character, but 10 for those of other alphabets.
		GetTextSize = function(_, text)
			local width = 0
			for _, code in utf8.codes(text) do
				width += if code < 128 then 8 else 10
			end
			return roblox.Vector2.new(width, 15)
		end,
	},
	ScriptEditorService = {
		UpdateSourceAsync = function(_, module, callback)
			if sourceHangs then
				lateWrite = callback
				coroutine.yield()
			end
			-- The real one yields, and has no limit.
			task.wait()
			longSources[module] = callback(module.Source or "")
		end,
	},
	ChangeHistoryService = {
		TryBeginRecording = function()
			table.insert(recordings, "open")
			return #recordings
		end,
		FinishRecording = function(_, id, operation)
			recordings[id] = operation
		end,
	},
}
local actions = {}
-- Whether a window that opens has the keyboard, as if the user clicked it right away.
local givesKeyboard = true
local pluginObject = {
	CreatePluginAction = function(_, id)
		actions[id] = fake("PluginAction")
		return actions[id]
	end,
	CreateToolbar = function()
		return {
			CreateButton = function(_, id)
				buttons[id] = fake("PluginToolbarButton", { SetActive = function() end })
				return buttons[id]
			end,
		}
	end,
	CreateDockWidgetPluginGuiAsync = function(_, id)
		widgets[id] = fake("DockWidgetPluginGui", {
			GetRelativeMousePosition = function()
				return mouse
			end,
		})
		widgets[id].Enabled = false
		widgets[id].AbsoluteSize = roblox.Vector2.new(520, 420)
		-- Studio leaves the keyboard where it was, but most tests are about a window that was clicked.
		local widget = widgets[id]
		widget:GetPropertyChangedSignal("Enabled"):Connect(function()
			if widget.Enabled and givesKeyboard then
				widget.WindowFocused:Fire()
			end
		end)
		return widget
	end,
	GetSetting = function(_, key)
		return store[key]
	end,
	SetSetting = function(_, key, value)
		store[key] = value
	end,
}

local anything = setmetatable({}, {
	__index = function(_, name)
		return setmetatable({}, {
			__index = function(_, item)
				return `{name}.{item}`
			end,
		})
	end,
})
local constructor = setmetatable({}, {
	__index = function()
		return function(...)
			return { ... }
		end
	end,
})

local fakeTask = table.clone(task)
fakeTask.spawn = function(callback, ...)
	if callback == error then
		table.insert(output, { "Error", (...) })
		return nil
	end
	return task.spawn(callback, ...)
end

local environment
local loaded = {}
local function load(name)
	if loaded[name] == nil then
		local source = fs.readFile(`src/{name}.luau`)
		loaded[name] = luau.load(source, { debugName = name, environment = environment })() or true
		if name == "SearchBar" then
			local real = loaded[name].showCurrent
			loaded[name].showCurrent = function(self)
				if watched then
					watched[self.matches] = true
				end
				return real(self)
			end
		end
		if name == "Converter" then
			local real = loaded[name].convert
			loaded[name].convert = function(...)
				convertCalls += 1
				if breakConverter then
					error("broken on purpose")
				end
				lastResult = real(...)
				if watched then
					-- The result, its messages, the selection, the options and the running thread.
					watched[lastResult] = true
					watched[lastResult.duplicates] = true
					watched[(...)] = true
					watched[(select(2, ...))] = true
					watched[coroutine.running()] = true
					if leaky then
						table.insert(kept, lastResult)
					end
				end
				return lastResult
			end
		end
	end
	return loaded[name]
end
environment = {
	game = {
		GetService = function(_, name)
			return services[name]
		end,
	},
	plugin = pluginObject,
	settings = function()
		return { Studio = studio }
	end,
	require = function(path)
		return load(string.match(path, "[^/]+$"))
	end,
	Instance = {
		new = function(className)
			local object = fake(className)
			if className == "ModuleScript" and sourceFails then
				getmetatable(object).__newindex = function(_, name)
					if name == "Source" then
						error("no permission")
					end
				end
			end
			return object
		end,
	},
	Enum = anything,
	UDim = constructor,
	UDim2 = roblox.UDim2,
	Vector2 = { new = roblox.Vector2.new, zero = roblox.Vector2.new(0, 0) },
	DockWidgetPluginGuiInfo = constructor,
	task = fakeTask,
	error = error,
	os = {
		clock = function()
			return os.clock() + clockOffset
		end,
	},
	typeof = typeof,
	print = function(text)
		table.insert(output, { "Print", text })
	end,
	warn = function(text)
		table.insert(output, { "Warning", text })
	end,
}

load("init.server")

local function findAll(root, className, found)
	found = found or {}
	for _, child in root._children do
		if child.ClassName == className then
			table.insert(found, child)
		end
		findAll(child, className, found)
	end
	return found
end

local window = widgets.InstanceToTypeOutput
local textBox = findAll(window, "TextBox")[1]

local function press(objects, options)
	selected, store, output, convertCalls = objects, options or {}, {}, 0
	buttons.InstanceToTypeConvert.Click:Fire()
end
local function settle(seconds)
	task.wait(seconds or 0.3)
end

local small = make("Model", "Car", { make("Part", "Body") })
local large = make("Folder", "Large")
for index = 1, 50 do
	make("Part", "Item" .. index).Parent = large
end

expect("dark Studio: light convert icon", buttons.InstanceToTypeConvert.Icon, "rbxassetid://84061969579452")
expect("dark Studio: light settings icon", buttons.InstanceToTypeSettings.Icon, "rbxassetid://137024674044268")
brightness = 1
themeChanged:Fire()
expect("light Studio: dark convert icon", buttons.InstanceToTypeConvert.Icon, "rbxassetid://86851721476657")
expect("light Studio: dark settings icon", buttons.InstanceToTypeSettings.Icon, "rbxassetid://126660989878095")
brightness = 0
themeChanged:Fire()

press({ small })
settle()
expect("window opens", window.Enabled, true)
expect("text shown", textBox.Text, "export type Car = Model & {\n\tBody: Part,\n}")
expect("text selected", textBox.SelectionStart, 1)

local ESCAPE, OTHER_KEY = { KeyCode = "KeyCode.Escape" }, { KeyCode = "KeyCode.C" }
local function findHint()
	for _, child in window._children[1]._children do
		if child.ClassName == "TextLabel" and child.Visible then
			return child.Text
		end
	end
	return nil
end
local function openWindow(windowOptions)
	press({ small }, windowOptions)
	settle(0.05)
end
expect("hint mentions Esc", findHint(), "Press Ctrl+C to copy (Cmd+C on Mac), Esc to close")
textBox.FocusLost:Fire(false, nil)
textBox.FocusLost:Fire(false, OTHER_KEY)
expect("clicking elsewhere keeps the window", window.Enabled, true)
textBox.FocusLost:Fire(false, ESCAPE)
expect("Esc closes the window", window.Enabled, false)
expect("Esc leaves no text", textBox.Text, "")
for _, object in { window._children[1], findAll(window, "ScrollingFrame")[1] } do
	openWindow()
	object.InputBegan:Fire(OTHER_KEY)
	expect(`other keys on {object.ClassName} keep the window`, window.Enabled, true)
	object.InputBegan:Fire(ESCAPE)
	expect(`Esc on {object.ClassName} without focus closes the window`, window.Enabled, false)
end
openWindow({ closeWithEscape = false })
textBox.FocusLost:Fire(false, ESCAPE)
findAll(window, "ScrollingFrame")[1].InputBegan:Fire(ESCAPE)
expect("setting off: Esc keeps the window", window.Enabled, true)
expect("setting off: hint doesn't mention Esc", findHint(), "Press Ctrl+C to copy (Cmd+C on Mac)")
openWindow()
expect("window opens again after Esc", window.Enabled, true)

-- After a click in Explorer the keyboard is there, and Ctrl+C would copy the object instead of the type.
local CLICK_FIRST = 'First click "Select All", then press Ctrl+C (Cmd+C on Mac)'
local READY = "Press Ctrl+C to copy (Cmd+C on Mac), Esc to close"
window.WindowFocusReleased:Fire()
expect("without the keyboard: asks for a click first", findHint(), CLICK_FIRST)
window.WindowFocused:Fire()
expect("a click in the window brings the hint back", findHint(), READY)
window.Enabled = false
givesKeyboard = false
openWindow()
expect("a new window asks for a click first", findHint(), CLICK_FIRST)
window.WindowFocused:Fire()
for _, child in window._children[1]._children do
	if child.ClassName == "TextButton" then
		child.Activated:Fire()
	end
end
task.wait(0.05)
expect(
	"after the click everything is selected",
	textBox.SelectionStart == 1 and textBox.CursorPosition,
	#textBox.Text + 1
)
expect("and the hint says it can be copied", findHint(), READY)
givesKeyboard = true

-- Without focus, Studio takes Esc to clear the selection in Explorer. Only that change can be noticed.
local isInGame = true
local chosen = {
	IsDescendantOf = function()
		return isInGame
	end,
}
local function clearSelection(point, focused)
	mouse = point
	services.Selection:Set({ chosen })
	if not focused then
		textBox:ReleaseFocus()
	end
	services.Selection:Set({})
end
local INSIDE, OUTSIDE = roblox.Vector2.new(100, 100), roblox.Vector2.new(-20, 100)
for _, point in { roblox.Vector2.new(100, -60), roblox.Vector2.new(560, 100), roblox.Vector2.new(100, 460) } do
	clearSelection(point)
	expect(`deselecting at {point} keeps the window`, window.Enabled, true)
end
clearSelection(OUTSIDE)
expect("deselecting outside the window keeps it", window.Enabled, true)
expect("deselecting outside stays deselected", #selected, 0)
textBox:CaptureFocus()
clearSelection(INSIDE, true)
expect("deselecting while the text is focused keeps the window", window.Enabled, true)
isInGame = false
clearSelection(INSIDE)
expect("deleting the selected object keeps the window", window.Enabled, true)
isInGame = true
services.Selection:Set({ chosen, chosen })
services.Selection:Set({ chosen })
expect("deselecting only one object keeps the window", window.Enabled, true)
clearSelection(INSIDE)
expect("an Esc that Studio takes closes the window", window.Enabled, false)
expect("and the selection is back", selected[1], chosen)
openWindow()
clearSelection(roblox.Vector2.new(100, -15))
expect("Esc after a click on the title closes the window", window.Enabled, false)
expect("Esc after a click on the title keeps the selection", selected[1], chosen)
clearSelection(INSIDE)
expect("a closed window leaves the selection alone", #selected, 0)
openWindow({ closeWithEscape = false })
clearSelection(INSIDE)
expect("setting off: that Esc keeps the window", window.Enabled, true)
expect("setting off: Studio may deselect", #selected, 0)
openWindow()
actions.InstanceToTypeSearch.Triggered:Fire()
task.wait(0.05)
local openSearch = findAll(window, "TextBox")[2]
openSearch:ReleaseFocus()
clearSelection(INSIDE)
expect("that Esc closes the search first", openSearch.Parent.Visible, false)
expect("and keeps the window", window.Enabled, true)
expect("and keeps the selection", selected[1], chosen)
openWindow()

press({ large }, { largeFileLimit = 100, largeFileLevel = "Error" })
settle()
expect("Error: no code was made", lastResult.code, "")
expect("Error: one red message", #output == 1 and output[1][1], "Error")
expect("Error: old type closed", window.Enabled, false)
expect("Error: no text kept", textBox.Text, "")

press({ small })
settle()
expect("works again after Error", window.Enabled, true)
window.Enabled = false
settle()
expect("closing the window frees the text", textBox.Text, "")

press({ large }, { largeFileLimit = 100 })
expect("Warning: shown before opening", #output == 1 and window.Enabled, false)
buttons.InstanceToTypeConvert.Click:Fire()
buttons.InstanceToTypeConvert.Click:Fire()
settle()
expect("pressing 3 times converts once", convertCalls, 1)
expect("Warning: still converts", window.Enabled, true)

press({ large }, { largeFileLimit = 100, largeFileLevel = "Off" })
settle()
expect("Off: silent", #output, 0)

local twins = make("Folder", "Twins", { make("Part", "A"), make("Part", "A") })
press({ twins }, { duplicateLevel = "Error", createModule = true })
settle()
expect("duplicate Error: no module", #lighting._children, 0)
expect("duplicate Error: nothing recorded", #recordings, 0)
expect("duplicate Error: window closed", window.Enabled, false)

press({ twins }, { duplicateVerbose = false })
settle()
expect("not verbose: one message", #output, 1)
local SHORT = "[Instance To Type] Twins has instances with the same name inside, used the first one of each"
local TIP = '\n\nTip: you can change or turn off this message under "Duplicate names" in the settings, and remove'
	.. " these tips there too. To open them, go to Add Tools -> Settings Instance To Type"
expect("short message with a tip", output[1][2], SHORT .. TIP)
press({ twins }, { showTips = false })
settle()
expect("tips turned off, verbose off by default", output[1][2], SHORT)
for level, kind in { Print = "Print", Error = "Error" } do
	press({ twins }, { duplicateLevel = level })
	settle()
	expect(`{level} has the tip`, output[1][1] == kind and output[1][2], SHORT .. TIP)
end
press({ twins }, { duplicateLevel = "Off" })
settle()
expect("Off: no message and no tip", #output, 0)
press({ small }, { duplicateVerbose = false })
settle()
expect("not verbose: silent without duplicates", #output, 0)

local noisy = make("Folder", "Noisy")
for index = 1, 100 do
	make("Folder", "Group" .. index, { make("Part", "A"), make("Part", "A") }).Parent = noisy
end
press({ noisy }, { duplicateVerbose = true })
settle()
expect("messages are capped", #output, 21)
expect("last message", output[21][2], "[Instance To Type] ...and 80 more like this" .. TIP)
expect("only the last message has the tip", string.find(output[20][2], "Tip", 1, true), nil)

breakConverter = true
press({ small })
settle()
breakConverter = false
expect("failure is reported", output[1][1], "Error")
expect("failure leaves no window", window.Enabled, false)
press({ small })
settle()
expect("button works after a failure", window.Enabled, true)

press({ small }, { createModule = true })
settle()
expect("module created", lighting._children[1] and lighting._children[1].Name, "CarType")
expect("module selected", selected[1], lighting._children[1])
expect("undo step committed", recordings[1], "FinishRecordingOperation.Commit")
expect("module mode closes old window", window.Enabled, false)

local pair = { make("Model", "Car1", { make("Part", "Wing") }), make("Model", "Car2") }
press(pair)
settle()
expect("comments are on by default", textBox.Text, "export type Car = Model & {\n\tWing: Part?, -- missing in Car2\n}")
press(pair, { optionalComments = false })
settle()
expect("comments can be turned off", textBox.Text, "export type Car = Model & {\n\tWing: Part?,\n}")

sourceFails = true
press({ small }, { createModule = true })
settle()
sourceFails = false
expect("blocked module: none left behind", #lighting._children, 1)
expect("blocked module: undo step cancelled", recordings[2], "FinishRecordingOperation.Cancel")
expect("blocked module: window opens instead", window.Enabled, true)

-- The code view: every line can be reached, numbers match, and selections are what gets copied.
local scroller = findAll(window, "ScrollingFrame")[1]
local function visibleLines()
	local lines, highlighted = {}, 0
	for _, label in findAll(window, "TextLabel") do
		if label.Visible and label.TextXAlignment == "TextXAlignment.Right" then
			table.insert(lines, { number = tonumber(label.Text), y = label.Position.Y.Offset })
		end
	end
	for index, label in
		ipairs((function()
			local texts = {}
			for _, label in findAll(window, "TextLabel") do
				if label.Visible and label.ZIndex == 3 then
					table.insert(texts, label)
				end
			end
			return texts
		end)())
	do
		lines[index].text = label.Text
	end
	for _, frame in findAll(window, "Frame") do
		if frame.Visible and frame.Size and frame.Size.Y.Offset == 17 then
			highlighted += 1
		end
	end
	return lines, highlighted
end
local function tick()
	for callback in table.clone(heartbeat) do
		callback()
	end
end
local function scrollTo(y)
	scroller.CanvasPosition = roblox.Vector2.new(0, y)
end
local function click(modifier)
	return {
		UserInputType = "UserInputType.MouseButton1",
		UserInputState = "UserInputState.Begin",
		IsModifierKeyDown = function(_, key)
			return key == modifier
		end,
	}
end
local function drag(fromPoint, toPoint)
	local input = click()
	mouse = fromPoint
	scroller.InputBegan:Fire(input)
	mouse = toPoint
	tick()
	input.UserInputState = "UserInputState.End"
	tick()
	task.wait()
	local from = math.min(textBox.SelectionStart, textBox.CursorPosition)
	return string.sub(textBox.Text, from, math.max(textBox.SelectionStart, textBox.CursorPosition) - 1)
end

local long = make("Folder", "Long")
for index = 1, 1032 do
	make("Part", string.format("Item%04d", index)).Parent = long
end
press({ long }, { largeFileLevel = "Off" })
settle()
local source = string.split(textBox.Text, "\n")
expect("long type: 1034 lines", #source, 1034)
expect("long type: over Roblox's drawing limit", #textBox.Text > 16384, true)
local allShown, mostRows, reached = true, 0, {}
local bottom = scroller.CanvasSize.Y.Offset - 360
for step = 0, bottom + 96, 97 do
	local y = math.min(step, bottom)
	scrollTo(y)
	local lines = visibleLines()
	mostRows = math.max(mostRows, #lines)
	for _, line in lines do
		reached[line.number] = true
		allShown = allShown
			and line.text == string.gsub(source[line.number], "\t", "    ")
			and line.y == 8 + (line.number - 1) * 17 - y
	end
	allShown = allShown and lines[1].y <= 8 and lines[#lines].y + 17 >= math.min(360, 8 + 1034 * 17 - y)
end
expect("every line is drawn in its place with its own number", allShown, true)
expect("scrolling reaches every line", #reached, 1034)
expect("few labels, however long the type is", mostRows <= 24, true)
scrollTo(scroller.CanvasSize.Y.Offset - 360)
local lines, highlighted = visibleLines()
expect("the last line can be reached", lines[#lines].number, 1034)
expect("the last line is the end of the type", lines[#lines].text, "}")
expect("select all covers the last lines too", highlighted, #lines)
expect("select all is the whole type", textBox.SelectionStart == 1 and textBox.CursorPosition, #textBox.Text + 1)
expect("no line numbers in the copied text", string.find(textBox.Text, "\n%s*%d"), nil)

scrollTo(0)
-- Four digits of 8 pixels with 8 on both sides, and then 8 in front of the text.
local LEFT = 4 * 8 + 16 + 8
local function at(line, column)
	return roblox.Vector2.new(LEFT + column * 8 + 1, 8 + (line - 1) * 17 + 5)
end
expect("drag inside a line", drag(at(1, 0), at(1, 6)), "export")
expect("drag backwards", drag(at(1, 6), at(1, 0)), "export")
expect("drag over lines", drag(at(1, 7), at(2, 4)), "type Long = Folder & {\n\t")
expect("highlight follows the drag", select(2, visibleLines()), 2)
drag(at(3, 5), at(3, 5))
expect("a click selects nothing", textBox.SelectionStart, -1)
expect("a click removes the highlight", select(2, visibleLines()), 0)
expect("a click ends the focus", textBox:IsFocused(), false)
local input = click()
mouse = at(1, 0)
scroller.InputBegan:Fire(input)
mouse = roblox.Vector2.new(100, 500)
for _ = 1, 100 do
	tick()
end
expect("dragging below the window scrolls", scroller.CanvasPosition.Y > 1000, true)
window.Enabled = false
tick()
expect("closing while dragging stops the drag", next(heartbeat), nil)

press({ long }, { largeFileLevel = "Off" })
settle()
mouse = roblox.Vector2.new(497, 100)
scroller.InputBegan:Fire(click())
expect("the scroll bar doesn't select", next(heartbeat), nil)
scroller.AbsoluteSize = roblox.Vector2.new(900, 1200)
lines = visibleLines()
expect("a bigger window shows more lines", lines[#lines].y + 17 >= 1200, true)
scroller.AbsoluteSize = roblox.Vector2.new(120, 40)
expect("a tiny window shows fewer lines", #visibleLines() <= 4, true)
scroller.AbsoluteSize = roblox.Vector2.new(500, 360)

local huge = make("Folder", "Huge")
for index = 1, 20000 do
	make("Part", "Item" .. index).Parent = huge
end
local started = os.clock()
press({ huge }, { largeFileLevel = "Off" })
print(string.format("     20002 lines open in %.2fs", os.clock() - started))
settle()
scrollTo(scroller.CanvasSize.Y.Offset - 360)
lines = visibleLines()
expect("the last of 20002 lines can be reached", lines[#lines].number, 20002)

-- Too long for one TextBox: copied in parts that together are the whole type.
local selectButton
for _, child in window._children[1]._children do
	if child.ClassName == "TextButton" then
		selectButton = child
	end
end
local function copied()
	local from = math.min(textBox.SelectionStart, textBox.CursorPosition)
	return string.sub(textBox.Text, from, math.max(textBox.SelectionStart, textBox.CursorPosition) - 1)
end
local function copyParts(label, object)
	press({ object }, { largeFileLevel = "Off" })
	settle()
	local code = lastResult.code
	local parts = { copied() }
	local count = tonumber(string.match(selectButton.Text, "^Select 2 of (%d+)$"))
	expect(`{label}: needs parts`, count ~= nil and count >= #code / 199999, true)
	expect(`{label}: hint names the part`, string.find(findHint(), `Part 1 of {count}`, 1, true) ~= nil, true)
	for _ = 2, count or 1 do
		selectButton.Activated:Fire()
		task.wait(0.05)
		table.insert(parts, copied())
	end
	expect(`{label}: the parts are the whole type`, table.concat(parts) == code, true)
	local whole = true
	for index, part in parts do
		whole = whole and utf8.len(part) ~= nil and (index == #parts or string.sub(part, -1) == "\n")
	end
	expect(`{label}: parts end at line ends`, whole, true)
	expect(`{label}: after the last part comes the first`, selectButton.Text, `Select 1 of {count}`)
	return code
end
local hugeCode = copyParts("huge", huge)

-- Without the keyboard, the first click has to select the first part and not skip it.
window.Enabled = false
givesKeyboard = false
press({ huge }, { largeFileLevel = "Off" })
settle()
local firstButton = selectButton.Text
expect("huge: the button starts with part 1", string.match(firstButton, "^Select 1 of %d+$") ~= nil, true)
expect("huge: asks to click it", findHint(), `First click "{firstButton}", then press Ctrl+C (Cmd+C on Mac)`)
window.WindowFocused:Fire()
selectButton.Activated:Fire()
task.wait(0.05)
expect("huge: the first click selects part 1", string.sub(hugeCode, 1, #copied()) == copied() and #copied() > 0, true)
expect("huge: then comes part 2", string.match(selectButton.Text, "^Select 2 of %d+$") ~= nil, true)
window.WindowFocusReleased:Fire()
expect("huge: pasting elsewhere keeps part 2", string.match(selectButton.Text, "^Select 2 of %d+$") ~= nil, true)
window.WindowFocused:Fire()
givesKeyboard = true
local cyrillic = make("Folder", "Cyrillic")
for index = 1, 9000 do
	make("Part", `Деталь{index}`).Parent = cyrillic
end
copyParts("Cyrillic", cyrillic)

press({ huge }, { largeFileLevel = "Off" })
settle()
-- Five digits here.
local function atHuge(line, column)
	local y = 8 + (line - 1) * 17 + 5 - scroller.CanvasPosition.Y
	return roblox.Vector2.new(5 * 8 + 16 + 8 + column * 8 + 1, y)
end
for _, line in { 2, 10000, 20001 } do
	scrollTo(math.min((line - 2) * 17, scroller.CanvasSize.Y.Offset - 360))
	expect(`drag at line {line} of a huge type`, drag(atHuge(line, 4), atHuge(line, 8)), "Item")
	expect(`highlight at line {line} of a huge type`, select(2, visibleLines()), 1)
end
scrollTo(0)
local dragStart = click()
mouse = atHuge(1, 0)
scroller.InputBegan:Fire(dragStart)
scrollTo(scroller.CanvasSize.Y.Offset - 360)
mouse = atHuge(20002, 1)
tick()
dragStart.UserInputState = "UserInputState.End"
tick()
task.wait()
expect("a drag over everything selects what fits", copied(), string.sub(hugeCode, 1, 199999))
expect("and highlights only that", select(2, visibleLines()), 0)

press({ huge }, { largeFileLevel = "Off", createModule = true })
settle()
local longModule = lighting._children[#lighting._children]
expect("long module is written in full", longSources[longModule], `--!strict\n\n{hugeCode}\n\nreturn nil\n`)
expect("long module: no error", #output, 0)
longModule:Destroy()
table.clear(longSources)

local modulesBefore = #lighting._children
sourceHangs = true
press({ huge }, { largeFileLevel = "Off", createModule = true })
settle()
expect("hanging module: waits at first", window.Enabled, false)
clockOffset += 60
settle()
sourceHangs = false
expect("hanging module: opens the window instead", window.Enabled, true)
expect("hanging module: is removed", #lighting._children, modulesBefore)
expect("hanging module: undo step cancelled", recordings[#recordings], "FinishRecordingOperation.Cancel")
expect("hanging module: a late write is cancelled", lateWrite(""), nil)
press({ small })
settle()
expect("hanging module: the button still works", convertCalls, 1)

-- Roblox doesn't allow names like this, but splitting one must not go on forever.
local CodeView = load("CodeView")
local brokenView = setmetatable({ code = string.rep("\128", 700000), lineStarts = { 1 } }, CodeView)
brokenView:splitIntoParts()
expect("broken text is split too", #brokenView.partStarts, 4)

press({ small })
settle()
expect("short type after a long one", copied(), "export type Car = Model & {\n\tBody: Part,\n}")
expect("short type has one part", selectButton.Text, "Select All")

-- Search
local CONTROL = "ModifierKey.Ctrl"
local function key(code, modifier)
	return {
		KeyCode = `KeyCode.{code}`,
		IsModifierKeyDown = function(_, wanted)
			return wanted == modifier
		end,
	}
end
local searchField = findAll(window, "TextBox")[2]
local searchRoot = searchField.Parent
local searchCount = findAll(searchRoot, "TextLabel")[1]
local function search(text)
	searchField.Text = text
	task.wait(0.2)
end
local function matchFrames()
	local all = 0
	for _, frame in findAll(window, "Frame") do
		if frame.Visible and frame.ZIndex == 2 and frame.Size.Y.Offset == 17 then
			all += 1
		end
	end
	return all
end
press({ long }, { largeFileLevel = "Off" })
settle()
expect("search is closed at first", searchRoot.Visible, false)
actions.InstanceToTypeSearch.Triggered:Fire()
task.wait(0.05)
expect("the shortcut opens the search", searchRoot.Visible, true)
expect("the shortcut focuses the field", searchField:IsFocused(), true)
search("ITEM010")
expect("search ignores case and counts", searchCount.Text, "1 of 10")
expect("all matches on screen are highlighted", matchFrames(), 10)
lines = visibleLines()
expect("search scrolls to the match", lines[1].number < 101 and lines[#lines].number > 101, true)
searchField.FocusLost:Fire(true, key("Return"))
expect("Enter goes to the next match", searchCount.Text, "2 of 10")
searchField.FocusLost:Fire(true, key("Return", "ModifierKey.Shift"))
searchField.FocusLost:Fire(true, key("Return", "ModifierKey.Shift"))
expect("Shift+Enter goes back, past the start to the end", searchCount.Text, "10 of 10")
task.wait(0.05)
expect("Enter keeps the field focused", searchField:IsFocused(), true)
searchField.Text = "Item1032"
searchField.FocusLost:Fire(true, key("Return"))
expect("Enter right after typing searches the new text", searchCount.Text, "1 of 1")
lines = visibleLines()
expect("a match at the end is on screen", lines[#lines].number, 1034)
search("nothing like this")
expect("no results", searchCount.Text, "No results")
expect("no results: nothing highlighted", matchFrames(), 0)
search("%d")
expect("search text is no pattern", searchCount.Text, "No results")
search("item")
expect("matches are capped", searchCount.Text, "1 of 1000+")
search("")
expect("empty search shows nothing", searchCount.Text .. matchFrames(), "0")
search("Item")
searchField.FocusLost:Fire(false, ESCAPE)
scroller.InputBegan:Fire(ESCAPE)
expect("Esc closes the search", searchRoot.Visible, false)
expect("Esc removes the highlights", matchFrames(), 0)
expect("the same Esc keeps the window", window.Enabled, true)
task.wait(0.25)
scroller.InputBegan:Fire(ESCAPE)
expect("the next Esc closes the window", window.Enabled, false)
actions.InstanceToTypeSearch.Triggered:Fire()
expect("the shortcut does nothing without the window", searchRoot.Visible, false)
press({ long }, { largeFileLevel = "Off" })
settle()
actions.InstanceToTypeSearch.Triggered:Fire()
expect("the shortcut opens the search", searchRoot.Visible, true)
searchField.Text = "Item"
press({ small })
settle()
expect("a new type closes the old search", searchRoot.Visible, false)
expect("a search that waited doesn't run", searchCount.Text .. matchFrames(), "0")

-- Ctrl+click
local garage = make("Folder", "Garage", {
	make("Folder", "Car", { make("Part", "Body"), make("Folder", "Engine", { make("Part", "Fan") }) }),
	make("Folder", "Left Door", { make("Part", "Handle") }),
})
for index = 1, 60 do
	make("Part", string.format("Tool%02d", index)).Parent = garage
end
press({ garage }, { splitNestedTypes = true })
settle()
source = string.split(textBox.Text, "\n")
local LEFT_PADDING = 3 * 8 + 16 + 8
local function controlClick(lineText, word)
	local number = table.find(source, lineText)
	local column = string.find(lineText, word, 1, true) - 1
	-- The tab in front is 4 characters wide.
	column += if string.sub(lineText, 1, 1) == "\t" then 3 else 0
	scrollTo(math.clamp((number - 5) * 17, 0, scroller.CanvasSize.Y.Offset - 360))
	mouse = roblox.Vector2.new(LEFT_PADDING + column * 8 + 9, 8 + (number - 1) * 17 + 5 - scroller.CanvasPosition.Y)
	scroller.InputBegan:Fire(click(CONTROL))
	-- Returns the highlighted line.
	for _, frame in findAll(window, "Frame") do
		if frame.Visible and frame.ZIndex == 1 and frame.Size.Y.Offset == 17 then
			local y = frame.Position.Y.Offset + scroller.CanvasPosition.Y
			return source[(y - 8) // 17 + 1], next(heartbeat)
		end
	end
	return nil, next(heartbeat)
end
textBox:ReleaseFocus()
expect(
	"Ctrl+click goes to the definition",
	controlClick("\tCar: GarageCar,", "GarageCar"),
	"export type GarageCar = Folder & {"
)
expect("Ctrl+click starts no selection", next(heartbeat), nil)
expect(
	"Ctrl+click works after a quoted key",
	controlClick('\t["Left Door"]: GarageLeftDoor,', "GarageLeftDoor"),
	"export type GarageLeftDoor = Folder & {"
)
drag(roblox.Vector2.new(60, 20), roblox.Vector2.new(60, 20))
expect("a click removes that highlight", controlClick("\tTool01: Part,", "Part"), nil)
expect("Ctrl+click on a key does nothing", controlClick("\tCar: GarageCar,", "Car"), nil)

press({ make("Folder", "Mixed", { make("Part", "Дверь") }) })
settle()
LEFT = 3 * 8 + 16 + 8
-- Tab, bracket and quote are 6 characters of 8 pixels. After them, each letter has 10.
local letters = roblox.Vector2.new(LEFT + 48 + 1, 30)
expect("other alphabets select whole letters", drag(letters, letters + roblox.Vector2.new(20, 0)), "Дв")

press({})
settle()
expect("nothing selected", output[1][2], "[Instance To Type] Select something in Explorer first")

press({ small })
window.Enabled = false
settle()
expect("closed while opening", textBox.Text, "")

store = {}
local settingsWindow = widgets.InstanceToTypeSettings
local rows = {}
for _, row in settingsWindow._children[1]._children do
	rows[row.Name] = row
end
local order = {}
for _, row in settingsWindow._children[1]._children do
	if row.LayoutOrder then
		table.insert(order, row)
	end
end
table.sort(order, function(a, b)
	return a.LayoutOrder < b.LayoutOrder
end)
for index, row in order do
	order[index] = row.Name
end
expect(
	"settings: checkboxes first, then the rest, both alphabetical",
	table.concat(order, " "),
	"closeWithEscape createModule optionalComments includeAttributes showTips splitNestedTypes useExport"
		.. " duplicateLevel nameCase unnameableLevel largeFileLevel"
)
local field = findAll(rows.largeFileLevel, "TextBox")[1]
field:CaptureFocus()
field.Text = "123"
expect("limit saved while typing", store.largeFileLimit, 123)
field:ReleaseFocus()
field:CaptureFocus()
field.Text = "abc"
field.FocusLost:Fire()
expect("invalid limit restored", field.Text, "123")
field.Text = "0"
field.FocusLost:Fire()
expect("zero limit restored", field.Text, "123")
field:CaptureFocus()
for _, text in { "12", "1", "" } do
	field.Text = text
end
field:ReleaseFocus()
expect("limit deleted digit by digit is restored", store.largeFileLimit, 123)
expect("and shown again", field.Text, "123")

local function openLists()
	local open = 0
	for _, row in rows do
		for _, child in row._children do
			if child.ClassName == "Frame" and child.Visible then
				open += 1
			end
		end
	end
	return open
end
findAll(rows.nameCase, "TextButton")[1].Activated:Fire()
findAll(rows.duplicateLevel, "TextButton")[1].Activated:Fire()
expect("one list open at a time", openLists(), 1)
for _, option in findAll(rows.duplicateLevel, "TextButton") do
	if option.Name == "Error" then
		option.Activated:Fire()
	end
end
expect("choice saved", store.duplicateLevel, "Error")
expect("list closes after choosing", openLists(), 0)
for _, child in rows.duplicateLevel._children do
	if child.Name == "duplicateVerbose" then
		child.Activated:Fire()
	end
end
expect("verbose checkbox saved", store.duplicateVerbose, true)
rows.useExport.Activated:Fire()
expect("checkbox saved", store.useExport, false)
rows.optionalComments.Activated:Fire()
expect("comments checkbox saved", store.optionalComments, false)

local options = { largeFileLimit = 100, largeFileLevel = "Error" }
local listeners = #themeChanged.callbacks
for index = 1, 200 do
	press({ if index % 2 == 0 then large else small }, options)
	task.wait()
end
-- A press during the one-frame wait is ignored on purpose, so finish with one that isn't.
settle()
press({ large }, options)
settle()
expect("200 presses add no listeners", #themeChanged.callbacks, listeners)
expect("200 presses leave no text", textBox.Text, "")

-- Everything a conversion creates is watched without being kept alive. Whatever is still there after
-- garbage collection is a leak.
-- Waits until at most `allowed` results are left. The time that takes depends on how busy the computer is,
-- but a real leak never gets there. Returns how many are left.
local function waitForCleanup(allowed, seconds)
	local alive
	local deadline = os.clock() + seconds
	repeat
		for _ = 1, 50 do
			local _garbage = table.create(50000, 0)
			task.wait()
		end
		alive = 0
		for _ in watched do
			alive += 1
		end
	until alive <= allowed or os.clock() > deadline
	return alive
end
local function leftovers(presses, pressOptions, seconds)
	watched = setmetatable({}, { __mode = "k" })
	for _ = 1, presses do
		press({ large }, pressOptions)
		settle(0.02)
		window.Enabled = false
		for _, module in table.clone(lighting._children) do
			module:Destroy()
		end
		table.clear(recordings)
	end
	settle()
	lastResult, selected, output = nil, {}, {}
	return waitForCleanup(0, seconds)
end
for label, pressOptions in
	{
		window = {},
		["too long with Error"] = { largeFileLimit = 100, largeFileLevel = "Error" },
		["too long with Warning"] = { largeFileLimit = 100 },
		["split and attributes"] = { splitNestedTypes = true, includeAttributes = true },
		["module"] = { createModule = true },
	}
do
	if process.args[1] and process.args[1] ~= label then
		continue
	end
	local alive = leftovers(200, pressOptions, 45)
	expect(`{label}: results still in memory after 200 conversions`, alive, 0)
end
if not process.args[1] or process.args[1] == "search" then
	watched = setmetatable({}, { __mode = "k" })
	for _ = 1, 40 do
		press({ large })
		settle(0.05)
		actions.InstanceToTypeSearch.Triggered:Fire()
		search("item")
		window.Enabled = false
	end
	local searches = 0
	for _ in watched do
		searches += 1
	end
	lastResult, selected, output = nil, {}, {}
	local alive = waitForCleanup(1, 45)
	expect("search: was watched", searches > 0, true)
	-- The empty list of the closed search is the one that may stay.
	expect("search: results still in memory after 40 searches", alive <= 1, true)
end
kept = {}
leaky = true
expect("the leak test notices a real leak", leftovers(20, {}, 10) >= 20, true)
leaky = false

helpers.finish()
