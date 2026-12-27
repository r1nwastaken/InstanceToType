--!strict
-- Keeps colors in step with the Studio theme.

local studio = (settings() :: any).Studio :: Studio

local Theme = {}

function Theme.getColor(color: Enum.StudioStyleGuideColor): Color3
	return studio.Theme:GetColor(color)
end

function Theme.isDark(): boolean
	local _, _, brightness = Theme.getColor(Enum.StudioStyleGuideColor.MainBackground):ToHSV()
	return brightness < 0.5
end

-- Runs `callback` now and again whenever the theme changes. There is no way to stop it, so only use
-- it for things that exist as long as the plugin does.
function Theme.observe(callback: () -> ())
	callback()
	studio.ThemeChanged:Connect(callback)
end

-- Colors properties of an object: Theme.apply(label, { TextColor3 = Enum.StudioStyleGuideColor.MainText })
function Theme.apply(object: GuiObject, colors: { [string]: Enum.StudioStyleGuideColor })
	Theme.observe(function()
		for property, color in colors do
			(object :: any)[property] = Theme.getColor(color)
		end
	end)
end

return Theme
