--!strict
-- The window that shows the generated type.
--
-- Studio doesn't give the keyboard to a window that a plugin opens, and plugins can't take it. Until the
-- user clicks in the window, Ctrl+C copies the object selected in Explorer, so the footer asks for a click.

local Selection = game:GetService("Selection")

local CodeView = require("./CodeView")
local SearchBar = require("./SearchBar")
local Settings = require("./Settings")
local Theme = require("./Theme")
local Ui = require("./Ui")

local FOOTER_HEIGHT = 44
local COPY_HINT = "Press Ctrl+C to copy (Cmd+C on Mac)"
-- Seconds. One press of Esc can arrive twice, and must not close the search and then the window.
local ESCAPE_PAUSE = 0.2
-- Studio draws the title and the borders around the window, so they aren't a part of its size. In pixels.
local TITLE_HEIGHT = 40
local BORDER_WIDTH = 8

local OutputWindow = {}
OutputWindow.__index = OutputWindow

type Fields = {
	plugin: Plugin,
	window: DockWidgetPluginGui,
	codeView: CodeView.CodeView,
	searchBar: SearchBar.SearchBar,
	hint: TextLabel,
	-- Shown instead of the hint while Ctrl+C wouldn't copy the type.
	warning: TextLabel,
	selectButton: TextButton,
	-- The part of the code that was selected last. Only a very long type has more than one.
	part: number,
	-- The part that the button selects.
	nextPart: number,
	-- Whether keys go to this window. Focusing a TextBox doesn't change that, only a click does.
	hasKeyboard: boolean,
	-- What is selected in Explorer. Empty while the window is closed.
	selected: { Instance },
}
export type OutputWindow = typeof(setmetatable({} :: Fields, OutputWindow))

local function createSelectButton(): TextButton
	local button = Instance.new("TextButton")
	button.AnchorPoint = Vector2.new(1, 0.5)
	button.Position = UDim2.new(1, -10, 1, -FOOTER_HEIGHT / 2)
	button.Size = UDim2.fromOffset(100, 28)
	button.BorderSizePixel = 0
	button.Font = Enum.Font.SourceSansSemibold
	button.TextSize = 16
	button.Text = "Select All"
	Theme.apply(button, {
		BackgroundColor3 = Enum.StudioStyleGuideColor.DialogMainButton,
		TextColor3 = Enum.StudioStyleGuideColor.DialogMainButtonText,
	})
	Ui.addCorner(button, 4)
	return button
end

local function createHint(font: Enum.Font, color: Enum.StudioStyleGuideColor): TextLabel
	local hint = Ui.createText(COPY_HINT, 16, font, color)
	hint.Position = UDim2.new(0, 12, 1, -FOOTER_HEIGHT + 4)
	hint.Size = UDim2.new(1, -130, 0, FOOTER_HEIGHT - 8)
	-- Uses two lines and then smaller text when the window is narrow.
	hint.TextWrapped = true
	hint.TextScaled = true
	local hintSize = Instance.new("UITextSizeConstraint")
	hintSize.MinTextSize = 9
	hintSize.MaxTextSize = 16
	hintSize.Parent = hint
	return hint
end

function OutputWindow.new(plugin: Plugin): OutputWindow
	local window =
		Ui.createWindow(plugin, "InstanceToTypeOutput", "Generated Type", Vector2.new(520, 420), Vector2.new(300, 200))

	local background = Instance.new("Frame")
	background.Size = UDim2.fromScale(1, 1)
	background.BorderSizePixel = 0
	background.Parent = window
	Theme.apply(background, { BackgroundColor3 = Enum.StudioStyleGuideColor.MainBackground })

	local codeView = CodeView.new(window, background)
	codeView.root.Size = UDim2.new(1, 0, 1, -FOOTER_HEIGHT)
	local searchBar = SearchBar.new(codeView)

	local hint = createHint(Enum.Font.SourceSans, Enum.StudioStyleGuideColor.DimmedText)
	hint.Parent = background
	local warning = createHint(Enum.Font.SourceSansSemibold, Enum.StudioStyleGuideColor.WarningText)
	warning.Parent = background

	local selectButton = createSelectButton()
	selectButton.Parent = background

	local self = setmetatable(
		{
			plugin = plugin,
			window = window,
			codeView = codeView,
			searchBar = searchBar,
			hint = hint,
			warning = warning,
			selectButton = selectButton,
			part = 1,
			nextPart = 1,
			hasKeyboard = false,
			selected = {},
		} :: Fields,
		OutputWindow
	)

	window.WindowFocused:Connect(function()
		self.hasKeyboard = true
		self:updateFooter()
	end)
	window.WindowFocusReleased:Connect(function()
		self.hasKeyboard = false
		self:updateFooter()
	end)
	selectButton.Activated:Connect(function()
		self:selectPart(self.nextPart)
	end)
	-- Studio keeps Ctrl+F for its own search and doesn't pass it on. Users pick their own keys in its settings.
	local searchAction = plugin:CreatePluginAction(
		"InstanceToTypeSearch",
		"Instance To Type: Search",
		"Searches in the window with the generated type",
		"",
		true
	)
	searchAction.Triggered:Connect(function()
		if window.Enabled then
			searchBar:open()
		end
	end)

	local searchClosedAt = 0
	-- Returns false when Esc has nothing to close.
	local function onEscape(): boolean
		if searchBar:isOpen() then
			searchClosedAt = os.clock()
			searchBar:close()
			return true
		elseif os.clock() - searchClosedAt > ESCAPE_PAUSE and Settings.get(plugin, "closeWithEscape") then
			self:hide()
			return true
		end
		return false
	end
	local function onKey(input: InputObject?)
		if input and input.KeyCode == Enum.KeyCode.Escape then
			onEscape()
		end
	end
	-- While the text is focused, Studio hides every key from plugins, Ctrl+C included. Esc only shows
	-- up as the reason why the focus was lost.
	for _, textBox in { codeView.textBox, searchBar.field } do
		textBox.FocusLost:Connect(function(_, input: InputObject?)
			onKey(input)
		end)
	end
	-- Without focus, keys go to whatever is under the mouse.
	for _, object in { background, codeView.scroller, searchBar.root } :: { GuiObject } do
		object.InputBegan:Connect(onKey)
	end

	-- Without focus, and with something selected in Explorer, Studio uses Esc to clear that selection and
	-- hides the key. A selection that is cleared while the mouse is in this window means Esc was pressed.
	Selection.SelectionChanged:Connect(function()
		if not window.Enabled then
			return
		end
		local before = self.selected
		self.selected = Selection:Get()
		if #before == 0 or #self.selected > 0 or not self:isMouseInside() then
			return
		elseif codeView.textBox:IsFocused() or searchBar.field:IsFocused() then
			return
		end
		for _, instance in before do
			if not instance:IsDescendantOf(game) then
				-- It was deleted, not deselected.
				return
			end
		end
		if onEscape() then
			Selection:Set(before)
		end
	end)

	-- A closed window keeps nothing: the text can be several megabytes.
	window:GetPropertyChangedSignal("Enabled"):Connect(function()
		if not window.Enabled then
			self.hasKeyboard = false
			self:clear()
		end
	end)

	return self
end

-- Whether the mouse is anywhere on the window, including its title.
function OutputWindow.isMouseInside(self: OutputWindow): boolean
	local mouse, size = self.window:GetRelativeMousePosition(), self.window.AbsoluteSize
	return mouse.X >= -BORDER_WIDTH
		and mouse.Y >= -TITLE_HEIGHT
		and mouse.X < size.X + BORDER_WIDTH
		and mouse.Y < size.Y + BORDER_WIDTH
end

function OutputWindow.clear(self: OutputWindow)
	self.selected = {}
	self.searchBar:close()
	self.codeView:setCode("")
end

-- Selects a part of the code to copy, which is all of it unless the type is very long.
function OutputWindow.selectPart(self: OutputWindow, part: number)
	self.part = part
	self.nextPart = part % #self.codeView.partStarts + 1
	self:updateFooter()
	self.codeView:selectPart(part)
end

function OutputWindow.updateFooter(self: OutputWindow)
	local count = #self.codeView.partStarts
	local escapeHint = if Settings.get(self.plugin, "closeWithEscape") then ", Esc to close" else ""
	if count > 1 then
		self.hint.Text =
			`Too long to copy at once. Part {self.part} of {count}: press Ctrl+C (Cmd+C on Mac), then the button for the next one{escapeHint}`
		self.selectButton.Text = `Select {self.nextPart} of {count}`
	else
		self.hint.Text = COPY_HINT .. escapeHint
		self.selectButton.Text = "Select All"
	end
	self.warning.Text = `First click "{self.selectButton.Text}", then press Ctrl+C (Cmd+C on Mac)`
	self.hint.Visible = self.hasKeyboard
	self.warning.Visible = not self.hasKeyboard
end

function OutputWindow.show(self: OutputWindow, code: string)
	self.searchBar:close()
	self.codeView:setCode(code)
	self.selected = Selection:Get()
	self.window.Enabled = true
	-- A window that was closed can't take focus until it has been drawn.
	task.wait()
	if self.window.Enabled then
		self:selectPart(1)
		if not self.hasKeyboard then
			-- The user has to click the button before copying even the first part.
			self.nextPart = 1
			self:updateFooter()
		end
	end
end

function OutputWindow.hide(self: OutputWindow)
	self:clear()
	self.window.Enabled = false
end

return OutputWindow
