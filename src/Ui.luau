--!strict
-- Building blocks that both windows are made of.

local Theme = require("./Theme")

local Ui = {}

-- A floating window that starts closed.
function Ui.createWindow(
	plugin: Plugin,
	id: string,
	title: string,
	size: Vector2,
	minSize: Vector2
): DockWidgetPluginGui
	local window = plugin:CreateDockWidgetPluginGuiAsync(
		id,
		DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, true, size.X, size.Y, minSize.X, minSize.Y)
	)
	window.Name = id
	window.Title = title
	window.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	return window
end

-- An area that scrolls as far as its contents reach.
function Ui.createScroller(direction: Enum.AutomaticSize, background: Enum.StudioStyleGuideColor): ScrollingFrame
	local scroller = Instance.new("ScrollingFrame")
	scroller.Size = UDim2.fromScale(1, 1)
	scroller.BorderSizePixel = 0
	scroller.CanvasSize = UDim2.new()
	scroller.AutomaticCanvasSize = direction
	scroller.ScrollBarThickness = 8
	-- Keeps the bars next to the contents instead of on top of them.
	scroller.VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar
	scroller.HorizontalScrollBarInset = Enum.ScrollBarInset.ScrollBar
	Theme.apply(scroller, {
		BackgroundColor3 = background,
		ScrollBarImageColor3 = Enum.StudioStyleGuideColor.ScrollBar,
	})
	return scroller
end

-- An invisible frame as wide as its parent and as high as its contents, which are stacked.
function Ui.createStack(gap: number): Frame
	local stack = Instance.new("Frame")
	stack.Size = UDim2.fromScale(1, 0)
	stack.AutomaticSize = Enum.AutomaticSize.Y
	stack.BackgroundTransparency = 1
	Ui.addLayout(stack, gap)
	return stack
end

function Ui.createText(text: string, size: number, font: Enum.Font, color: Enum.StudioStyleGuideColor): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Font = font
	label.TextSize = size
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Text = text
	Theme.apply(label, { TextColor3 = color })
	return label
end

-- Stacks everything in `parent` from top to bottom, by LayoutOrder.
function Ui.addLayout(parent: GuiObject, gap: number)
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, gap)
	layout.Parent = parent
end

function Ui.addPadding(parent: GuiObject, horizontal: number, vertical: number)
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, vertical)
	padding.PaddingBottom = UDim.new(0, vertical)
	padding.PaddingLeft = UDim.new(0, horizontal)
	padding.PaddingRight = UDim.new(0, horizontal)
	padding.Parent = parent
end

function Ui.addCorner(parent: GuiObject, radius: number)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius)
	corner.Parent = parent
end

return Ui
