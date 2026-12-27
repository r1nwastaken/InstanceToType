--!strict
-- The search in the corner of the code. Finds text and moves between the matches.

local CodeView = require("./CodeView")
local Theme = require("./Theme")
local Ui = require("./Ui")

local HEIGHT = 32
local MAX_WIDTH = 340
local BUTTON_WIDTH = 26
local COUNT_WIDTH = 84
-- One letter can be in a huge type hundreds of thousands of times, and nobody goes through all of them.
local MAX_MATCHES = 1000
-- Seconds without typing before the search starts.
local TYPING_PAUSE = 0.15

local SearchBar = {}
SearchBar.__index = SearchBar

type Fields = {
	codeView: CodeView.CodeView,
	root: Frame,
	field: TextBox,
	count: TextLabel,
	-- Where each match starts in the code.
	matches: { number },
	current: number,
	-- What the matches are for. Differs from the field while the user types.
	searchedText: string,
	-- Goes up with every change, so a search that waits can tell that it's outdated.
	version: number,
}
export type SearchBar = typeof(setmetatable({} :: Fields, SearchBar))

-- Returns where `text` starts in `code`, ignoring upper and lower case.
local function findAll(code: string, text: string): { number }
	local matches = {}
	if text == "" then
		return matches
	end
	local lowerCode, lowerText = string.lower(code), string.lower(text)
	local start = string.find(lowerCode, lowerText, 1, true)
	while start and #matches < MAX_MATCHES do
		table.insert(matches, start)
		start = string.find(lowerCode, lowerText, start + #lowerText, true)
	end
	return matches
end

local function createButton(text: string, fromRight: number): TextButton
	local button = Instance.new("TextButton")
	button.Position = UDim2.new(1, -fromRight * BUTTON_WIDTH - 3, 0, 3)
	button.Size = UDim2.new(0, BUTTON_WIDTH, 1, -6)
	button.BorderSizePixel = 0
	button.Font = Enum.Font.SourceSansSemibold
	button.TextSize = 14
	button.Text = text
	Theme.apply(button, {
		BackgroundColor3 = Enum.StudioStyleGuideColor.MainBackground,
		TextColor3 = Enum.StudioStyleGuideColor.MainText,
	})
	return button
end

function SearchBar.new(codeView: CodeView.CodeView): SearchBar
	local root = Instance.new("Frame")
	root.AnchorPoint = Vector2.new(1, 0)
	root.Position = UDim2.new(1, -14, 0, 6)
	root.Size = UDim2.new(1, -20, 0, HEIGHT)
	root.BorderSizePixel = 1
	root.ZIndex = 4
	root.Visible = false
	-- Keeps clicks on the bar from reaching the code under it.
	root.Active = true
	Theme.apply(root, {
		BackgroundColor3 = Enum.StudioStyleGuideColor.MainBackground,
		BorderColor3 = Enum.StudioStyleGuideColor.InputFieldBorder,
	})
	local limit = Instance.new("UISizeConstraint")
	limit.MaxSize = Vector2.new(MAX_WIDTH, HEIGHT)
	limit.Parent = root

	local taken = BUTTON_WIDTH * 3 + COUNT_WIDTH + 12
	local field = Instance.new("TextBox")
	field.Position = UDim2.fromOffset(4, 4)
	field.Size = UDim2.new(1, -taken, 1, -8)
	field.BorderSizePixel = 0
	field.ClearTextOnFocus = false
	field.ClipsDescendants = true
	field.Font = Enum.Font.Code
	field.TextSize = 15
	field.TextXAlignment = Enum.TextXAlignment.Left
	field.PlaceholderText = "Search"
	field.Text = ""
	field.Parent = root
	Theme.apply(field, {
		BackgroundColor3 = Enum.StudioStyleGuideColor.InputFieldBackground,
		TextColor3 = Enum.StudioStyleGuideColor.MainText,
		PlaceholderColor3 = Enum.StudioStyleGuideColor.DimmedText,
	})
	Ui.addPadding(field, 6, 0)

	local count = Ui.createText("", 14, Enum.Font.SourceSans, Enum.StudioStyleGuideColor.DimmedText)
	count.Position = UDim2.new(1, -BUTTON_WIDTH * 3 - COUNT_WIDTH - 5, 0, 0)
	count.Size = UDim2.new(0, COUNT_WIDTH, 1, 0)
	count.TextXAlignment = Enum.TextXAlignment.Center
	count.Parent = root

	local previousButton = createButton("▲", 3)
	previousButton.Parent = root
	local nextButton = createButton("▼", 2)
	nextButton.Parent = root
	-- Not "✕", which the font doesn't have. This one is small, so it needs a bigger size.
	local closeButton = createButton("×", 1)
	closeButton.TextSize = 24
	closeButton.Parent = root
	root.Parent = codeView.root

	local self = setmetatable(
		{
			codeView = codeView,
			root = root,
			field = field,
			count = count,
			matches = {},
			current = 0,
			searchedText = "",
			version = 0,
		} :: Fields,
		SearchBar
	)

	field:GetPropertyChangedSignal("Text"):Connect(function()
		self.version += 1
		local version = self.version
		if not root.Visible then
			return
		end
		task.delay(TYPING_PAUSE, function()
			if self.version == version and root.Visible then
				self:search()
			end
		end)
	end)
	field.FocusLost:Connect(function(enterPressed, input: InputObject?)
		if enterPressed and root.Visible then
			local backwards = input ~= nil and input:IsModifierKeyDown(Enum.ModifierKey.Shift)
			self:move(if backwards then -1 else 1)
			self:focus()
		end
	end)
	previousButton.Activated:Connect(function()
		self:move(-1)
	end)
	nextButton.Activated:Connect(function()
		self:move(1)
	end)
	closeButton.Activated:Connect(function()
		self:close()
	end)

	return self
end

function SearchBar.isOpen(self: SearchBar): boolean
	return self.root.Visible
end

function SearchBar.focus(self: SearchBar)
	-- Waits a moment, so the key that led here isn't typed into the field.
	task.defer(function()
		if self.root.Visible then
			self.field:CaptureFocus()
		end
	end)
end

function SearchBar.open(self: SearchBar)
	self.root.Visible = true
	self:focus()
end

function SearchBar.close(self: SearchBar)
	self.root.Visible = false
	self.version += 1
	self.matches = {}
	self.current = 0
	self.searchedText = ""
	self.field.Text = ""
	self.count.Text = ""
	self.codeView:setMatches({}, 0, 0)
	if self.field:IsFocused() then
		self.field:ReleaseFocus()
	end
end

function SearchBar.showCurrent(self: SearchBar)
	local total = #self.matches
	local text = self.searchedText
	if text == "" then
		self.count.Text = ""
	elseif total == 0 then
		self.count.Text = "No results"
	else
		self.count.Text = `{self.current} of {total}{if total == MAX_MATCHES then "+" else ""}`
	end
	self.codeView:setMatches(self.matches, #text, self.current)
	if self.current > 0 then
		self.codeView:reveal(self.matches[self.current], #text)
	end
end

function SearchBar.search(self: SearchBar)
	-- Any search that still waits would find the same.
	self.version += 1
	-- Stays at the match it was on while the user types more of the word.
	local from = self.matches[self.current] or self.codeView:firstVisibleByte()
	self.searchedText = self.field.Text
	self.matches = findAll(self.codeView.code, self.searchedText)
	self.current = if #self.matches > 0 then 1 else 0
	for index, start in self.matches do
		if start >= from then
			self.current = index
			break
		end
	end
	self:showCurrent()
end

-- Goes to the next match, or to the previous one with -1. Starts over at the end.
function SearchBar.move(self: SearchBar, step: number)
	if self.field.Text ~= self.searchedText then
		-- Enter was pressed before the search started.
		self:search()
		return
	end
	if #self.matches > 0 then
		self.current = (self.current - 1 + step) % #self.matches + 1
		self:showCurrent()
	end
end

return SearchBar
