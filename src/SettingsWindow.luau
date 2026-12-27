--!strict
-- The settings window. Every entry in Settings.definitions gets a row: a checkbox, a number field or
-- a list to pick from. Changes are saved right away.

local Settings = require("./Settings")
local Theme = require("./Theme")
local Ui = require("./Ui")

local CHECKBOX_SPACE = 28

-- Closes whichever list is open, so only one is open at a time.
local closeOpenList: (() -> ())? = nil

-- The label of a setting with its description underneath.
local function createTexts(definition: Settings.Definition): Frame
	local texts = Ui.createStack(0)

	local function addText(
		order: number,
		text: string,
		size: number,
		font: Enum.Font,
		color: Enum.StudioStyleGuideColor
	)
		local label = Ui.createText(text, size, font, color)
		label.Size = UDim2.fromScale(1, 0)
		label.AutomaticSize = Enum.AutomaticSize.Y
		label.TextWrapped = true
		label.LayoutOrder = order
		label.Parent = texts
	end
	addText(1, definition.label, 17, Enum.Font.SourceSansSemibold, Enum.StudioStyleGuideColor.MainText)
	addText(2, definition.description, 15, Enum.Font.SourceSans, Enum.StudioStyleGuideColor.DimmedText)
	return texts
end

local function styleField(field: TextButton | TextBox)
	-- Both classes have all of these, but the type checker can't set properties on a union.
	local object = field :: any
	object.Size = UDim2.new(1, 0, 0, 26)
	object.BorderSizePixel = 1
	object.Font = Enum.Font.SourceSans
	object.TextSize = 16
	object.TextXAlignment = Enum.TextXAlignment.Left
	Theme.apply(object, {
		BackgroundColor3 = Enum.StudioStyleGuideColor.InputFieldBackground,
		BorderColor3 = Enum.StudioStyleGuideColor.InputFieldBorder,
		TextColor3 = Enum.StudioStyleGuideColor.MainText,
	})
	Ui.addPadding(object, 8, 0)
end

-- A row with its texts on top and room for a field underneath.
local function createFieldRow(definition: Settings.Definition): Frame
	local row = Ui.createStack(5)
	createTexts(definition).Parent = row
	return row
end

local function createNumberRow(plugin: Plugin, definition: Settings.Definition): GuiObject
	local row = createFieldRow(definition)

	local field = Instance.new("TextBox")
	styleField(field)
	field.LayoutOrder = 1
	field.ClearTextOnFocus = false
	field.Parent = row

	local function render()
		field.Text = string.format("%d", Settings.get(plugin, definition.key))
	end
	render()

	-- Nil when the text isn't a whole number above 0.
	local function readNumber(): number?
		local digits = string.match(field.Text, "^%s*(%d+)%s*$")
		local number = digits and tonumber(digits)
		return if number and number >= 1 then math.min(number, 1e9) else nil
	end

	local before = Settings.get(plugin, definition.key)
	field.Focused:Connect(function()
		before = Settings.get(plugin, definition.key)
	end)
	-- Saved while typing, so pressing Convert straight away already uses the new number.
	field:GetPropertyChangedSignal("Text"):Connect(function()
		local number = readNumber()
		if number then
			Settings.set(plugin, definition.key, number)
		end
	end)
	-- Anything else goes back to the number from before the typing. Not to the last one that was saved:
	-- deleting 100000 digit by digit saves every number down to 1.
	field.FocusLost:Connect(function()
		if not readNumber() then
			Settings.set(plugin, definition.key, before)
		end
		render()
	end)

	return row
end

local function createChoiceRow(plugin: Plugin, definition: Settings.Definition, choices: { string }): GuiObject
	local row = createFieldRow(definition)

	local field = Instance.new("TextButton")
	styleField(field)
	field.LayoutOrder = 1
	field.Parent = row

	local arrow = Ui.createText("▼", 11, Enum.Font.SourceSans, Enum.StudioStyleGuideColor.DimmedText)
	arrow.Size = UDim2.fromScale(1, 1)
	arrow.TextXAlignment = Enum.TextXAlignment.Right
	arrow.Parent = field

	local list = Ui.createStack(0)
	list.LayoutOrder = 2
	list.Visible = false
	list.Parent = row

	local options: { [string]: TextButton } = {}

	local function render()
		local current = Settings.get(plugin, definition.key)
		field.Text = current
		for choice, option in options do
			option.Text = `{if choice == current then "✓  " else "     "}{choice}`
		end
	end

	local function close()
		list.Visible = false
		closeOpenList = nil
	end

	for order, choice in choices do
		local option = Instance.new("TextButton")
		styleField(option)
		option.Name = choice
		option.LayoutOrder = order
		option.Parent = list
		option.Activated:Connect(function()
			Settings.set(plugin, definition.key, choice)
			close()
			render()
		end)
		options[choice] = option
	end
	render()

	field.Activated:Connect(function()
		local wasOpen = list.Visible
		if closeOpenList then
			closeOpenList()
		end
		if not wasOpen then
			list.Visible = true
			closeOpenList = close
		end
	end)

	return row
end

local function createToggleRow(plugin: Plugin, definition: Settings.Definition): GuiObject
	-- The whole row can be clicked, not only the checkbox.
	local row = Instance.new("TextButton")
	row.Size = UDim2.fromScale(1, 0)
	row.AutomaticSize = Enum.AutomaticSize.Y
	row.BackgroundTransparency = 1
	row.Text = ""

	local checkbox = Instance.new("TextLabel")
	checkbox.Position = UDim2.fromOffset(0, 1)
	checkbox.Size = UDim2.fromOffset(18, 18)
	checkbox.Font = Enum.Font.SourceSansBold
	checkbox.TextSize = 18
	checkbox.Parent = row
	Ui.addCorner(checkbox, 3)

	local texts = createTexts(definition)
	texts.Position = UDim2.fromOffset(CHECKBOX_SPACE, 0)
	texts.Size = UDim2.new(1, -CHECKBOX_SPACE, 0, 0)
	texts.Parent = row

	local function render()
		local enabled = Settings.get(plugin, definition.key)
		checkbox.Text = if enabled then "✓" else ""
		checkbox.TextColor3 = Theme.getColor(Enum.StudioStyleGuideColor.DialogMainButtonText)
		checkbox.BackgroundColor3 = Theme.getColor(
			if enabled then Enum.StudioStyleGuideColor.DialogMainButton else Enum.StudioStyleGuideColor.InputFieldBorder
		)
	end
	Theme.observe(render)

	row.Activated:Connect(function()
		Settings.set(plugin, definition.key, not Settings.get(plugin, definition.key))
		render()
	end)

	return row
end

local function createRow(plugin: Plugin, definition: Settings.Definition): GuiObject
	if definition.choices then
		return createChoiceRow(plugin, definition, definition.choices)
	elseif type(definition.default) == "number" then
		return createNumberRow(plugin, definition)
	end
	return createToggleRow(plugin, definition)
end

-- Checkboxes first, then everything with a list or a field. Both in alphabetical order.
local function sortDefinitions(): { Settings.Definition }
	local sorted = table.clone(Settings.definitions)
	table.sort(sorted, function(a, b)
		local aIsCheckbox, bIsCheckbox = type(a.default) == "boolean", type(b.default) == "boolean"
		if aIsCheckbox ~= bIsCheckbox then
			return aIsCheckbox
		end
		return string.lower(a.label) < string.lower(b.label)
	end)
	return sorted
end

local SettingsWindow = {}

function SettingsWindow.new(plugin: Plugin): DockWidgetPluginGui
	local window = Ui.createWindow(
		plugin,
		"InstanceToTypeSettings",
		"Instance To Type Settings",
		Vector2.new(380, 560),
		Vector2.new(260, 200)
	)

	local list = Ui.createScroller(Enum.AutomaticSize.Y, Enum.StudioStyleGuideColor.MainBackground)
	list.ScrollingDirection = Enum.ScrollingDirection.Y
	list.Parent = window
	Ui.addPadding(list, 14, 14)
	Ui.addLayout(list, 12)

	local rows: { [string]: GuiObject } = {}
	for _, definition in Settings.definitions do
		local row = createRow(plugin, definition)
		row.Name = definition.key
		row.Parent = if definition.parent then rows[definition.parent] else list
		rows[definition.key] = row
	end
	for order, definition in sortDefinitions() do
		-- A row inside another one has to come after that row's own texts, field and list.
		rows[definition.key].LayoutOrder = order + 10
	end

	return window
end

return SettingsWindow
