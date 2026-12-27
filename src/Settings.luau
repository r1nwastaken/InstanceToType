--!strict
-- All settings and their defaults. To add one, add its key and its definition here: the settings
-- window makes a row for it by itself, and sorts them.

export type Key =
	"createModule"
	| "closeWithEscape"
	| "includeAttributes"
	| "splitNestedTypes"
	| "useExport"
	| "optionalComments"
	| "nameCase"
	| "largeFileLevel"
	| "largeFileLimit"
	| "duplicateLevel"
	| "duplicateVerbose"
	| "unnameableLevel"
	| "showTips"

export type Level = "Off" | "Print" | "Warning" | "Error"

export type Definition = {
	key: Key,
	label: string,
	description: string,
	-- A boolean is shown as a checkbox, a number as a field and a string as a list of `choices`.
	default: any,
	choices: { string }?,
	-- Shows this setting inside another one, which has to come first.
	parent: Key?,
}

local LEVELS = { "Off", "Print", "Warning", "Error" }

local Settings = {}

Settings.definitions = {
	{
		key = "createModule",
		label = "Create ModuleScript in Lighting",
		description = "Puts the type in a new ModuleScript instead of opening the window.",
		default = false,
	},
	{
		key = "closeWithEscape",
		label = "Close the window with Esc",
		description = "Pressing Esc in the window with the type closes it, just like its X button.",
		default = true,
	},
	{
		key = "includeAttributes",
		label = "Include attributes",
		description = "Adds a separate type for each object that has attributes.",
		default = false,
	},
	{
		key = "splitNestedTypes",
		label = "Split nested types",
		description = "Gives every object with children its own named type.",
		default = false,
	},
	{
		key = "useExport",
		label = "Use export",
		description = 'Writes "export type" instead of "type".',
		default = true,
	},
	{
		key = "optionalComments",
		label = "Explain optional types",
		description = 'Writes a comment like "-- missing in Car3" next to everything marked with "?".'
			.. " Only happens when you convert several objects at once.",
		default = true,
	},
	{
		key = "nameCase",
		label = "Name case",
		description = "How the main type and attribute types are named. Children keep their real names.",
		default = "PascalCase",
		choices = {
			"PascalCase",
			"camelCase",
			"snake_case",
			"UPPER_SNAKE_CASE",
			"lowercase",
		},
	},
	{
		key = "largeFileLevel",
		label = "Very large file",
		description = "Roblox Studio may freeze or fail to open a type with too many characters."
			.. " This tells you in Output before it opens. Error also stops the conversion.",
		default = "Warning",
		choices = LEVELS,
	},
	{
		key = "largeFileLimit",
		label = "Character limit",
		description = "A type with more characters than this counts as very large.",
		default = 100000,
		parent = "largeFileLevel",
	},
	{
		key = "duplicateLevel",
		label = "Duplicate names",
		description = "Tells you when instances share the same name, because only the first one is used."
			.. " Error also stops the conversion.",
		default = "Warning",
		choices = LEVELS,
	},
	{
		key = "duplicateVerbose",
		label = "Verbose",
		description = "Lists every duplicate name and where it is. Turned off, you get one short message.",
		default = false,
		parent = "duplicateLevel",
	},
	{
		key = "unnameableLevel",
		label = "Names without Latin letters or digits",
		description = "Tells you when a type is named after the object's class, because its own name can't be used."
			.. " Error also stops the conversion.",
		default = "Warning",
		choices = LEVELS,
	},
	{
		key = "showTips",
		label = "Show tips",
		description = "Ends messages in Output with a tip on how to change or turn them off.",
		default = true,
	},
} :: { Definition }

-- The name of a setting in the settings window.
function Settings.getLabel(key: Key): string
	for _, definition in Settings.definitions do
		if definition.key == key then
			return definition.label
		end
	end
	error(`Unknown setting "{key}"`)
end

-- Returns the default when nothing valid is saved.
function Settings.get(plugin: Plugin, key: Key): any
	local saved = plugin:GetSetting(key)
	for _, definition in Settings.definitions do
		if definition.key == key then
			local valid = type(saved) == type(definition.default)
				and (not definition.choices or table.find(definition.choices, saved) ~= nil)
			return if valid then saved else definition.default
		end
	end
	error(`Unknown setting "{key}"`)
end

function Settings.set(plugin: Plugin, key: Key, value: any)
	plugin:SetSetting(key, value)
end

return Settings
