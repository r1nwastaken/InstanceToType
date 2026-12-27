--!strict
-- Shows code of any length with line numbers, and lets the user select and copy it.
--
-- Roblox draws only the first 16384 characters of a text object. So the whole code sits in a TextBox
-- that is covered up and only used for selecting and copying, and just the lines that fit on screen are
-- drawn on top of it. The line numbers aren't part of that TextBox, so they are never copied.
--
-- A TextBox can't hold 200000 bytes or more. Longer code is copied in parts, and the TextBox only has
-- the piece of it that is around the selection.

local RunService = game:GetService("RunService")
local TextService = game:GetService("TextService")

local Theme = require("./Theme")
local Ui = require("./Ui")

local FONT = Enum.Font.Code
local TEXT_SIZE = 15
local TAB = "    "
local PADDING = 8
-- How far a selection sticks out past the end of a line when it continues on the next one.
local LINE_BREAK_WIDTH = 6
-- Pixels per frame while a selection is dragged past the top or bottom.
local MAX_SCROLL_SPEED = 40
-- In bytes.
local MAX_TEXT_LENGTH = 199999
local NO_LIMIT = Vector2.new(1e6, 1e6)

local CodeView = {}
CodeView.__index = CodeView

type Row = {
	number: TextLabel,
	text: TextLabel,
	highlight: Frame,
	-- One for each search match on the line. Reused too.
	matches: { Frame },
}

type Fields = {
	window: DockWidgetPluginGui,
	root: Frame,
	-- Holds the code, or a piece of it when it's too long. Its selection is what Ctrl+C copies.
	textBox: TextBox,
	-- Where the text of the TextBox starts in `code`.
	textStart: number,
	-- Invisible, on top of everything. Only does the scrolling and gets the mouse.
	scroller: ScrollingFrame,
	gutter: Frame,
	page: Frame,
	rows: { Row },
	code: string,
	-- Where each line starts in `code`.
	lineStarts: { number },
	-- Where each part that can be copied at once starts in `code`. Only one, unless the code is too long.
	partStarts: { number },
	charWidth: number,
	lineHeight: number,
	gutterWidth: number,
	-- The selected bytes of `code`, from the first up to but not including the second.
	selectionStart: number,
	selectionEnd: number,
	drag: RBXScriptConnection?,
	-- The definition that Ctrl+click jumped to. Highlighted instead of the selection.
	jumpStart: number,
	jumpEnd: number,
	-- Where the search matches start, how long they are, and the number of the current one.
	matches: { number },
	matchLength: number,
	currentMatch: number,
}
export type CodeView = typeof(setmetatable({} :: Fields, CodeView))

local function measure(text: string): Vector2
	return TextService:GetTextSize(text, TEXT_SIZE, FONT, NO_LIMIT)
end

local function expandTabs(text: string): string
	return (string.gsub(text, "\t", TAB))
end

local function createFrame(parent: GuiObject, zIndex: number): Frame
	local frame = Instance.new("Frame")
	frame.BorderSizePixel = 0
	frame.ClipsDescendants = true
	frame.ZIndex = zIndex
	frame.Parent = parent
	return frame
end

local function createTextBox(): TextBox
	local textBox = Instance.new("TextBox")
	textBox.Size = UDim2.fromScale(1, 1)
	textBox.BackgroundTransparency = 1
	textBox.TextTransparency = 1
	textBox.ClearTextOnFocus = false
	textBox.TextEditable = false
	textBox.MultiLine = true
	textBox.TextWrapped = false
	textBox.RichText = false
	textBox.Font = FONT
	textBox.TextSize = TEXT_SIZE
	textBox.TextXAlignment = Enum.TextXAlignment.Left
	textBox.TextYAlignment = Enum.TextYAlignment.Top
	textBox.Text = ""
	return textBox
end

function CodeView.new(window: DockWidgetPluginGui, parent: GuiObject): CodeView
	local root = createFrame(parent, 1)
	Theme.apply(root, { BackgroundColor3 = Enum.StudioStyleGuideColor.ScriptBackground })

	local textBox = createTextBox()
	textBox.Parent = root

	local cover = createFrame(root, 2)
	cover.Size = UDim2.fromScale(1, 1)
	Theme.apply(cover, { BackgroundColor3 = Enum.StudioStyleGuideColor.ScriptBackground })
	local gutter = createFrame(cover, 1)
	Theme.apply(gutter, { BackgroundColor3 = Enum.StudioStyleGuideColor.ScriptSideWidget })
	local page = createFrame(cover, 1)
	page.BackgroundTransparency = 1

	local scroller = Ui.createScroller(Enum.AutomaticSize.None, Enum.StudioStyleGuideColor.ScriptBackground)
	scroller.BackgroundTransparency = 1
	scroller.ZIndex = 3
	scroller.Parent = root

	local self = setmetatable(
		{
			window = window,
			root = root,
			textBox = textBox,
			textStart = 1,
			scroller = scroller,
			gutter = gutter,
			page = page,
			rows = {},
			code = "",
			lineStarts = {},
			partStarts = {},
			charWidth = 0,
			lineHeight = 0,
			gutterWidth = 0,
			selectionStart = 0,
			selectionEnd = 0,
			drag = nil,
			jumpStart = 0,
			jumpEnd = 0,
			matches = {},
			matchLength = 0,
			currentMatch = 0,
		} :: Fields,
		CodeView
	)

	for _, property in { "CanvasPosition", "AbsoluteSize" } do
		scroller:GetPropertyChangedSignal(property):Connect(function()
			self:render()
		end)
	end
	-- Also covers what the TextBox does by itself, like Ctrl+A and Shift with the arrow keys.
	for _, property in { "CursorPosition", "SelectionStart" } do
		textBox:GetPropertyChangedSignal(property):Connect(function()
			if not self.drag then
				self:readSelection()
			end
		end)
	end
	scroller.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 and self.code ~= "" then
			if input:IsModifierKeyDown(Enum.ModifierKey.Ctrl) or input:IsModifierKeyDown(Enum.ModifierKey.Meta) then
				self:goToDefinition(self:positionAt(window:GetRelativeMousePosition(), true))
			else
				self:startDrag(input)
			end
		end
	end)

	-- The colors of matches are set while drawing.
	Theme.observe(function()
		self:render()
	end)

	return self
end

-- The width of the text in pixels. Tabs have to be expanded already.
function CodeView.widthOf(self: CodeView, text: string): number
	if string.find(text, "[\128-\255]") then
		-- Other alphabets come from other fonts, with other widths.
		return measure(text).X
	end
	return #text * self.charWidth
end

-- The first byte of a line, and the byte of its line break.
function CodeView.lineBounds(self: CodeView, line: number): (number, number)
	local nextStart = self.lineStarts[line + 1]
	return self.lineStarts[line], if nextStart then nextStart - 1 else #self.code + 1
end

function CodeView.setCode(self: CodeView, code: string)
	self:stopDrag()
	self.code = code
	self.selectionStart, self.selectionEnd = 0, 0
	self.jumpStart, self.jumpEnd = 0, 0
	self.matches, self.matchLength, self.currentMatch = {}, 0, 0

	-- Every character of this font is equally wide. Measuring many at once avoids rounding. The limits
	-- are for a font that isn't loaded yet, which has no size.
	local sample = measure(string.rep("0", 100))
	self.charWidth = if sample.X > 0 then sample.X / 100 else TEXT_SIZE / 2
	self.lineHeight = math.max(math.ceil(sample.Y), TEXT_SIZE) + 2

	local lineStarts = {}
	local widest = 0
	if code ~= "" then
		local longest, longestBytes = "", 0
		local start = 1
		while start do
			table.insert(lineStarts, start)
			local lineBreak = string.find(code, "\n", start, true)
			local line = expandTabs(string.sub(code, start, (lineBreak or #code + 1) - 1))
			-- Measuring every line would be slow, so only the longest one of each kind is.
			local characters = utf8.len(line) or #line
			widest = math.max(widest, characters * self.charWidth)
			if #line > longestBytes then
				longest, longestBytes = line, #line
			end
			start = if lineBreak then lineBreak + 1 else nil :: any
		end
		widest = math.max(widest, self:widthOf(longest))
	end
	self.lineStarts = lineStarts
	self:splitIntoParts()
	self:setText(self:partBounds(1))

	local digits = math.max(#tostring(#lineStarts), 3)
	self.gutterWidth = math.ceil(digits * self.charWidth) + PADDING * 2
	self.gutter.Size = UDim2.new(0, self.gutterWidth, 1, 0)
	self.page.Position = UDim2.fromOffset(self.gutterWidth, 0)
	self.page.Size = UDim2.new(1, -self.gutterWidth, 1, 0)
	self.scroller.CanvasPosition = Vector2.zero
	self.scroller.CanvasSize = UDim2.fromOffset(
		self.gutterWidth + math.ceil(widest) + PADDING * 3,
		#lineStarts * self.lineHeight + PADDING * 2
	)
	self:render()
end

-- The closest place at or before a byte where the code can be cut without breaking a character.
function CodeView.cutBefore(self: CodeView, position: number): number
	-- A character has at most 4 bytes. More steps than that mean the text is broken, and going on could
	-- end up before the start of a part, which would then be split forever.
	for start = position, math.max(position - 3, 1), -1 do
		local byte = string.byte(self.code, start)
		if not byte or byte < 128 or byte >= 192 then
			return start
		end
	end
	return position
end

function CodeView.splitIntoParts(self: CodeView)
	local partStarts = { 1 }
	local start = 1
	while #self.code - start + 1 > MAX_TEXT_LENGTH do
		local limit = start + MAX_TEXT_LENGTH
		-- Whole lines, unless a single one is too long.
		local line = self.lineStarts[self:lineOf(limit)]
		start = if line > start then line else self:cutBefore(limit)
		table.insert(partStarts, start)
	end
	self.partStarts = partStarts
end

-- The first byte of a part, and the byte after its last one.
function CodeView.partBounds(self: CodeView, part: number): (number, number)
	return self.partStarts[part], self.partStarts[part + 1] or #self.code + 1
end

-- Puts a piece of the code in the TextBox, from the first byte up to but not including the second.
function CodeView.setText(self: CodeView, from: number, to: number)
	self.textStart = from
	self.textBox.Text = string.sub(self.code, from, to - 1)
end

-- Makes sure that a piece of the code is in the TextBox, with as much around it as fits.
function CodeView.fitText(self: CodeView, from: number, to: number)
	if from >= self.textStart and to <= self.textStart + #self.textBox.Text then
		return
	end
	local around = (MAX_TEXT_LENGTH - (to - from)) // 2
	local start = self:cutBefore(math.clamp(from - around, 1, math.max(#self.code - MAX_TEXT_LENGTH + 1, 1)))
	self:setText(start, self:cutBefore(math.min(start + MAX_TEXT_LENGTH, #self.code + 1)))
end

function CodeView.createRow(self: CodeView): Row
	local number = Ui.createText("", TEXT_SIZE, FONT, Enum.StudioStyleGuideColor.DimmedText)
	number.Size = UDim2.new(1, -PADDING, 0, self.lineHeight)
	number.TextXAlignment = Enum.TextXAlignment.Right
	number.Parent = self.gutter

	local highlight = createFrame(self.page, 1)
	Theme.apply(highlight, { BackgroundColor3 = Enum.StudioStyleGuideColor.ScriptSelectionBackground })

	local text = Ui.createText("", TEXT_SIZE, FONT, Enum.StudioStyleGuideColor.ScriptText)
	text.ZIndex = 3
	text.Parent = self.page

	return { number = number, text = text, highlight = highlight, matches = {} }
end

-- Places a highlight behind the part of a line that is between two bytes, or hides it if there is none.
function CodeView.renderHighlight(
	self: CodeView,
	highlight: Frame,
	line: number,
	x: number,
	y: number,
	startByte: number,
	endByte: number
)
	local first, lineBreak = self:lineBounds(line)
	local from = math.max(startByte, first)
	local to = math.min(endByte, lineBreak + 1)
	highlight.Visible = from < to
	if from < to then
		local left = math.round(self:widthOf(expandTabs(string.sub(self.code, first, from - 1))))
		local right = math.round(self:widthOf(expandTabs(string.sub(self.code, first, math.min(to, lineBreak) - 1))))
		if to > lineBreak then
			right += LINE_BREAK_WIDTH
		end
		highlight.Position = UDim2.fromOffset(x + left, y)
		highlight.Size = UDim2.fromOffset(right - left, self.lineHeight)
	end
end

function CodeView.renderMatches(self: CodeView, row: Row, line: number, x: number, y: number)
	local first, lineBreak = self:lineBounds(line)
	-- Finds the first match on the line or after it.
	local low, high = 1, #self.matches + 1
	while low < high do
		local middle = (low + high) // 2
		if self.matches[middle] < first then
			low = middle + 1
		else
			high = middle
		end
	end

	local used = 0
	while self.matches[low] and self.matches[low] < lineBreak do
		used += 1
		local frame = row.matches[used]
		if not frame then
			frame = createFrame(self.page, 2)
			row.matches[used] = frame
		end
		frame.BackgroundColor3 = Theme.getColor(
			if low == self.currentMatch
				then Enum.StudioStyleGuideColor.ScriptFindSelectionBackground
				else Enum.StudioStyleGuideColor.ScriptMatchingWordSelectionBackground
		)
		self:renderHighlight(frame, line, x, y, self.matches[low], self.matches[low] + self.matchLength)
		low += 1
	end
	for index = used + 1, #row.matches do
		row.matches[index].Visible = false
	end
end

-- Draws the lines that are on screen. Rows are reused, so there are never more than fit in the window.
function CodeView.render(self: CodeView)
	-- Positions are whole pixels. Rounding only the scrolling keeps everything on a line together.
	local position = self.scroller.CanvasPosition
	local scroll = Vector2.new(math.round(position.X), math.round(position.Y))
	local height = self.scroller.AbsoluteSize.Y
	local first = math.max(math.floor((scroll.Y - PADDING) / self.lineHeight) + 1, 1)
	local last = math.min(math.ceil((scroll.Y - PADDING + height) / self.lineHeight), #self.lineStarts)
	local x = PADDING - scroll.X
	local textWidth = self.scroller.CanvasSize.X.Offset
	local selectedFrom, selectedTo = self.selectionStart, self.selectionEnd
	if self.jumpStart > 0 then
		selectedFrom, selectedTo = self.jumpStart, self.jumpEnd
	end

	for index = 1, math.max(last - first + 1, #self.rows) do
		local line = first + index - 1
		local isUsed = line <= last
		local row = self.rows[index]
		if not row then
			row = self:createRow()
			self.rows[index] = row
		end
		row.number.Visible = isUsed
		row.text.Visible = isUsed
		if isUsed then
			local start, lineBreak = self:lineBounds(line)
			local y = PADDING + (line - 1) * self.lineHeight - scroll.Y
			row.number.Text = tostring(line)
			row.number.Position = UDim2.fromOffset(0, y)
			row.text.Text = expandTabs(string.sub(self.code, start, lineBreak - 1))
			-- Twice as high as the line, because Roblox leaves out text that doesn't fit its label, and
			-- other alphabets can be taller. The text is centered, so it still ends up on its line.
			row.text.Position = UDim2.fromOffset(x, y - self.lineHeight // 2)
			row.text.Size = UDim2.fromOffset(textWidth, self.lineHeight * 2)
			self:renderHighlight(row.highlight, line, x, y, selectedFrom, selectedTo)
			self:renderMatches(row, line, x, y)
		else
			row.text.Text = ""
			row.highlight.Visible = false
			for _, match in row.matches do
				match.Visible = false
			end
		end
	end
end

function CodeView.setMatches(self: CodeView, matches: { number }, length: number, current: number)
	self.matches, self.matchLength, self.currentMatch = matches, length, current
	self:render()
end

function CodeView.firstVisibleByte(self: CodeView): number
	local line = math.ceil((self.scroller.CanvasPosition.Y - PADDING) / self.lineHeight) + 1
	return self.lineStarts[math.max(line, 1)] or 1
end

function CodeView.lineOf(self: CodeView, position: number): number
	local low, high = 1, #self.lineStarts
	while low < high do
		local middle = math.ceil((low + high) / 2)
		if self.lineStarts[middle] <= position then
			low = middle
		else
			high = middle - 1
		end
	end
	return low
end

-- Scrolls only as far as needed to see a part of a line. A line that is out of view ends up in the middle.
function CodeView.reveal(self: CodeView, position: number, length: number)
	local scroller = self.scroller
	local line = self:lineOf(position)
	local first = self.lineStarts[line]
	local left = PADDING + self:widthOf(expandTabs(string.sub(self.code, first, position - 1)))
	local right = left + self:widthOf(string.sub(self.code, position, position + length - 1))
	local top = PADDING + (line - 1) * self.lineHeight

	local size = scroller.AbsoluteSize - Vector2.new(self.gutterWidth, 0)
	local canvas = scroller.CanvasSize
	local x, y = scroller.CanvasPosition.X, scroller.CanvasPosition.Y
	if top < y + self.lineHeight or top + self.lineHeight * 2 > y + size.Y then
		y = top - (size.Y - self.lineHeight) / 2
	end
	if left < x or right > x + size.X - PADDING * 2 then
		x = left - size.X / 3
	end
	-- Goes back to the start of the lines when that shows it too.
	if right < size.X - PADDING * 2 then
		x = 0
	end
	scroller.CanvasPosition = Vector2.new(
		math.clamp(x, 0, math.max(canvas.X.Offset - scroller.AbsoluteSize.X, 0)),
		math.clamp(y, 0, math.max(canvas.Y.Offset - size.Y, 0))
	)
end

-- The name of the type at a position in the code. Nil for keys and comments, which aren't types.
function CodeView.typeNameAt(self: CodeView, position: number): string?
	local first, lineBreak = self:lineBounds(self:lineOf(position))
	local line = string.sub(self.code, first, lineBreak - 1)
	local index = position - first + 1

	local _, keyEnd = string.find(line, "^%s*[%w_]+: ")
	if not keyEnd and string.find(line, '^%s*%["') then
		_, keyEnd = string.find(line, '"]: ', 1, true)
	end
	local comment = string.find(line, " -- ", keyEnd or 1, true)
	if (keyEnd and index <= keyEnd) or (comment and index > comment) then
		return nil
	end

	local before = string.match(string.sub(line, 1, index - 1), "[%w_]*$") or ""
	local after = string.match(string.sub(line, index), "^[%w_]*") or ""
	return if before .. after ~= "" then before .. after else nil
end

-- Jumps to the line that defines the type at a position. Does nothing for Roblox's own types.
function CodeView.goToDefinition(self: CodeView, position: number)
	local name = self:typeNameAt(position)
	if not name then
		return
	end
	local definition = `type {name} =`
	local start = string.find(self.code, definition, 1, true)
	while start do
		-- It has to be a whole line, not a part of some name or comment.
		local line = self.lineStarts[self:lineOf(start)]
		if start == line or string.sub(self.code, line, start - 1) == "export " then
			self.jumpStart = start + #"type "
			self.jumpEnd = self.jumpStart + #name
			self:reveal(self.jumpStart, #name)
			self:render()
			return
		end
		start = string.find(self.code, definition, start + 1, true)
	end
end

function CodeView.setSelection(self: CodeView, from: number, to: number)
	self.selectionStart, self.selectionEnd = math.min(from, to), math.max(from, to)
	self:render()
end

function CodeView.readSelection(self: CodeView)
	local cursor, start = self.textBox.CursorPosition, self.textBox.SelectionStart
	-- Both are -1 without focus, and the start also when nothing is selected.
	if cursor < 1 or start < 1 then
		self:setSelection(0, 0)
	else
		self:setSelection(cursor + self.textStart - 1, start + self.textStart - 1)
	end
end

-- Selects in the TextBox too, so that Ctrl+C copies it. Selects less when it's too long to copy at once.
function CodeView.select(self: CodeView, from: number, to: number)
	local textBox = self.textBox
	local code = self.code
	self.jumpStart, self.jumpEnd = 0, 0
	local first, last = math.min(from, to), math.max(from, to)
	if last - first > MAX_TEXT_LENGTH then
		last = self:cutBefore(first + MAX_TEXT_LENGTH)
		from, to = first, last
	end
	self:fitText(first, last)
	local textStart = self.textStart
	textBox:CaptureFocus()
	-- Focusing moves the cursor, so the selection has to be set afterwards.
	task.defer(function()
		-- By now the window can be closed or show something else.
		if not self.window.Enabled or self.code ~= code or self.textStart ~= textStart or self.drag then
			return
		end
		textBox.CursorPosition = to - textStart + 1
		textBox.SelectionStart = from - textStart + 1
		self:readSelection()
	end)
end

function CodeView.selectPart(self: CodeView, part: number)
	self:stopDrag()
	local from, to = self:partBounds(part)
	if #self.partStarts > 1 then
		-- Exactly this part, so that Ctrl+A selects the same.
		self:setText(from, to)
		self:reveal(from, 0)
	end
	self:select(from, to)
end

-- The byte of `code` that is closest to a point in the window. With `under`, the one that is right there.
function CodeView.positionAt(self: CodeView, point: Vector2, under: boolean?): number
	local offset = point - self.scroller.AbsolutePosition + self.scroller.CanvasPosition
	local line = math.clamp(math.floor((offset.Y - PADDING) / self.lineHeight) + 1, 1, #self.lineStarts)
	local x = offset.X - self.gutterWidth - PADDING
	local first, lineBreak = self:lineBounds(line)
	local text = string.sub(self.code, first, lineBreak - 1)

	-- Everywhere the cursor can go. Characters of other alphabets are several bytes long.
	local stops = {}
	for index = 1, #text do
		local byte = string.byte(text, index)
		if byte < 128 or byte >= 192 then
			table.insert(stops, index)
		end
	end
	table.insert(stops, #text + 1)

	local function xOf(stop: number): number
		return self:widthOf(expandTabs(string.sub(text, 1, stops[stop] - 1)))
	end
	-- Finds the last stop that isn't right of the point.
	local low, high = 1, #stops
	while low < high do
		local middle = math.ceil((low + high) / 2)
		if xOf(middle) <= x then
			low = middle
		else
			high = middle - 1
		end
	end
	if not under and low < #stops and x - xOf(low) > xOf(low + 1) - x then
		low += 1
	end
	return first + stops[low] - 1
end

function CodeView.stopDrag(self: CodeView)
	if self.drag then
		self.drag:Disconnect()
		self.drag = nil
	end
end

-- Selects from where the mouse was pressed to where it is, until the button is released.
function CodeView.startDrag(self: CodeView, input: InputObject)
	local scroller = self.scroller
	local function getMouse(): Vector2
		return self.window:GetRelativeMousePosition()
	end
	local corner = scroller.AbsolutePosition + scroller.AbsoluteSize
	local pressed = getMouse()
	if pressed.X >= corner.X - scroller.ScrollBarThickness or pressed.Y >= corner.Y - scroller.ScrollBarThickness then
		-- That was a scroll bar.
		return
	end

	self:stopDrag()
	self.jumpStart, self.jumpEnd = 0, 0
	local anchor = self:positionAt(pressed)
	local cursor = anchor
	self:setSelection(anchor, cursor)

	-- Checked every frame, because the window gets no mouse events once the mouse has left it.
	self.drag = RunService.Heartbeat:Connect(function()
		if input.UserInputState == Enum.UserInputState.End or not self.window.Enabled then
			self:stopDrag()
			if anchor ~= cursor and self.window.Enabled then
				self:select(anchor, cursor)
			else
				-- Nothing to copy.
				self.textBox:ReleaseFocus()
			end
			return
		end

		local mouse = getMouse()
		local top = scroller.AbsolutePosition.Y
		local past = math.min(mouse.Y - top, 0) + math.max(mouse.Y - top - scroller.AbsoluteSize.Y, 0)
		if past ~= 0 then
			local step = math.clamp(past, -MAX_SCROLL_SPEED, MAX_SCROLL_SPEED)
			scroller.CanvasPosition += Vector2.new(0, step)
		end
		local position = self:positionAt(mouse)
		if position ~= cursor then
			cursor = position
			self:setSelection(anchor, cursor)
		end
	end)
end

return CodeView
