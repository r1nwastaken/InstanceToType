--!strict
-- Instance To Type: turns the objects selected in Explorer into a Luau type.
-- This script makes the toolbar buttons and connects them to everything else.

local ChangeHistoryService = game:GetService("ChangeHistoryService")
local Lighting = game:GetService("Lighting")
local ScriptEditorService = game:GetService("ScriptEditorService")
local Selection = game:GetService("Selection")

local Converter = require("@self/Converter")
local OutputWindow = require("@self/OutputWindow")
local Settings = require("@self/Settings")
local SettingsWindow = require("@self/SettingsWindow")
local Theme = require("@self/Theme")

local PREFIX = "[Instance To Type]"
-- Where users find the settings button in Studio.
local SETTINGS_PATH = "Add Tools -> Settings Instance To Type"
-- Printing thousands of lines would freeze Studio by itself.
local MAX_MESSAGES = 20
-- In bytes. Source can't be set to anything longer.
local MAX_SOURCE_LENGTH = 199999
-- Seconds to wait for Studio to write a long source.
local SOURCE_TIMEOUT = 15
-- Toolbar icons can't be tinted, so there is a light one for dark Studio and a dark one for light Studio.
local ICONS = {
	convertLight = "rbxassetid://84061969579452",
	convertDark = "rbxassetid://86851721476657",
	settingsLight = "rbxassetid://137024674044268",
	settingsDark = "rbxassetid://126660989878095",
}

local toolbar = plugin:CreateToolbar("Instance To Type")
local convertButton = toolbar:CreateButton(
	"InstanceToTypeConvert",
	"Turn the selected objects into a Luau type",
	"",
	"Convert Instance To Type"
)
local settingsButton =
	toolbar:CreateButton("InstanceToTypeSettings", "Open the settings", "", "Settings Instance To Type")
convertButton.ClickableWhenViewportHidden = true
settingsButton.ClickableWhenViewportHidden = true

Theme.observe(function()
	local isDark = Theme.isDark()
	convertButton.Icon = if isDark then ICONS.convertLight else ICONS.convertDark
	settingsButton.Icon = if isDark then ICONS.settingsLight else ICONS.settingsDark
end)

local outputWindow = OutputWindow.new(plugin)
local settingsWindow = SettingsWindow.new(plugin)

local function getSetting(key: Settings.Key): any
	return Settings.get(plugin, key)
end

-- Writes one message to Output.
local function log(level: Settings.Level, message: string)
	local text = `{PREFIX} {message}`
	if level == "Print" then
		print(text)
	elseif level == "Warning" then
		warn(text)
	elseif level == "Error" then
		-- In its own thread, so the message is shown in red without stopping this one.
		task.spawn(error, text, 0)
	end
end

-- Writes messages the way a setting asks. Returns false when the conversion should stop.
local function report(setting: Settings.Key, messages: { string }): boolean
	if #messages == 0 then
		return true
	end
	local level: Settings.Level = getSetting(setting)

	local shown = table.move(messages, 1, math.min(#messages, MAX_MESSAGES), 1, {})
	if #messages > MAX_MESSAGES then
		table.insert(shown, `...and {#messages - MAX_MESSAGES} more like this`)
	end
	if getSetting("showTips") then
		-- Only under the last one, so a long list doesn't repeat it on every line.
		shown[#shown] ..= `\n\nTip: you can change or turn off this message under "{Settings.getLabel(setting)}" in the` .. ` settings, and remove these tips there too. To open them, go to {SETTINGS_PATH}`
	end
	for _, message in shown do
		log(level, message)
	end
	return level ~= "Error"
end

-- Replaces the list of duplicates with one short message, unless the user wants all of them.
local function describeDuplicates(selected: { Instance }, duplicates: { string }): { string }
	if #duplicates == 0 or getSetting("duplicateVerbose") then
		return duplicates
	end
	local subject = if #selected == 1 then `{selected[1]:GetFullName()} has` else "The selected objects have"
	return { `{subject} instances with the same name inside, used the first one of each` }
end

-- Writes a source of any length. Throws when that fails or takes too long, because waiting forever would
-- leave the convert button dead.
local function writeLongSource(module: ModuleScript, source: string)
	local finished, timedOut = false, false
	local problem: any = nil
	task.spawn(function()
		local ok, result = pcall(function()
			ScriptEditorService:UpdateSourceAsync(module, function(): string?
				-- Nil cancels a write that comes too late.
				return if timedOut then nil else source
			end)
		end)
		if not ok then
			problem = result
		end
		finished = true
	end)

	local deadline = os.clock() + SOURCE_TIMEOUT
	while not finished do
		if os.clock() > deadline then
			timedOut = true
			error("Studio took too long to write it", 0)
		end
		task.wait()
	end
	if problem ~= nil then
		error(problem, 0)
	end
end

-- Puts the type in a new ModuleScript, as a single undo step. Returns the problem if that failed.
local function createModule(result: Converter.Result): string?
	local recording = ChangeHistoryService:TryBeginRecording("Create type module")
	local module = Instance.new("ModuleScript")
	local ok, problem = pcall(function()
		module.Name = result.moduleName
		local source = `--!strict\n\n{result.code}\n\nreturn nil\n`
		if #source <= MAX_SOURCE_LENGTH then
			module.Source = source
			module.Parent = Lighting
		else
			module.Parent = Lighting
			writeLongSource(module, source)
		end
	end)

	if ok then
		Selection:Set({ module })
	else
		module:Destroy()
	end
	if recording then
		ChangeHistoryService:FinishRecording(
			recording,
			if ok then Enum.FinishRecordingOperation.Commit else Enum.FinishRecordingOperation.Cancel
		)
	end
	return if ok then nil else tostring(problem)
end

-- Returns the code to show in the window, or nil when there is nothing to show.
local function convert(selected: { Instance }): string?
	local limit = getSetting("largeFileLimit")
	local result = Converter.convert(selected, {
		nameCase = getSetting("nameCase"),
		includeAttributes = getSetting("includeAttributes"),
		splitNestedTypes = getSetting("splitNestedTypes"),
		useExport = getSetting("useExport"),
		optionalComments = getSetting("optionalComments"),
		maxCharacters = limit,
		stopWhenTooLong = getSetting("largeFileLevel") == "Error",
	})

	if result.tooLong then
		local message = `This type has more than {limit} characters, which is your limit.`
			.. " Roblox Studio may freeze or fail to open it"
		if not report("largeFileLevel", { message }) then
			return nil
		end
	end

	-- Both are reported before stopping, so the user sees every problem at once.
	local duplicatesAllowed = report("duplicateLevel", describeDuplicates(selected, result.duplicates))
	local namesAllowed = report("unnameableLevel", result.unnameable)
	if not (duplicatesAllowed and namesAllowed) then
		return nil
	end
	if result.tooLong then
		-- Lets Output show the message before Studio has to handle the text.
		task.wait(0.1)
	end

	if getSetting("createModule") then
		local problem = createModule(result)
		if not problem then
			return nil
		end
		log("Warning", `Couldn't create the ModuleScript, opened the window instead: {problem}`)
	end
	return result.code
end

local converting = false

local function convertSelection()
	-- Pressing the button again while a conversion waits must not start a second one.
	if converting then
		return
	end
	local selected = Selection:Get()
	if #selected == 0 then
		log("Warning", "Select something in Explorer first")
		return
	end

	converting = true
	-- Protected, so a failure can never leave `converting` on and the button dead.
	local ok, problem = pcall(function()
		local code = convert(selected)
		if code then
			outputWindow:show(code)
		else
			-- Otherwise the previous type would stay open and look like the new one.
			outputWindow:hide()
		end
	end)
	converting = false

	if not ok then
		outputWindow:hide()
		log("Error", `Couldn't convert the selection: {problem}`)
	end
end

convertButton.Click:Connect(function()
	-- Studio keeps a clicked button pressed in, and this one has nothing to stay on for.
	convertButton:SetActive(false)
	convertSelection()
end)

settingsButton.Click:Connect(function()
	settingsWindow.Enabled = not settingsWindow.Enabled
end)
-- Also runs when the window is closed with its own X.
settingsWindow:GetPropertyChangedSignal("Enabled"):Connect(function()
	settingsButton:SetActive(settingsWindow.Enabled)
end)
