--!strict
-- Turns object names into valid Luau names.

local ClassData = require("./ClassData")

export type Case = "PascalCase" | "camelCase" | "snake_case" | "UPPER_SNAKE_CASE" | "lowercase"

local function toSet(text: string): { [string]: boolean }
	local set = {}
	for word in string.gmatch(text, "%S+") do
		set[word] = true
	end
	return set
end

local KEYWORDS = toSet([[
	and break do else elseif end false for function if in local
	nil not or repeat return then true until while
]])

-- Types that aren't classes. A generated type with one of these names would replace the real one.
local BUILT_IN_TYPES = toSet([[
	Axes BrickColor CFrame Color3 ColorSequence ColorSequenceKeypoint Content DateTime Enum EnumItem
	Faces Font Instance NumberRange NumberSequence NumberSequenceKeypoint Object PathWaypoint
	PhysicalProperties Random Ray RaycastParams RaycastResult RBXScriptConnection RBXScriptSignal
	Rect Region3 SharedTable TweenInfo UDim UDim2 Vector2 Vector2int16 Vector3 Vector3int16

	any boolean buffer class continue export integer never number string thread type typeof
	unknown vector
]])

local ESCAPES = {
	["\\"] = "\\\\",
	['"'] = '\\"',
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
}

-- Spaces, digits and symbols at the end of a name, like in "Car 2" or "Car_(3)".
local NUMBERING = "[%s_%-%.%(%)%d]+$"

local Names = {}

-- Writes a table key: Body stays Body, but Left Door becomes ["Left Door"].
function Names.formatKey(name: string): string
	if string.match(name, "^[%a_][%w_]*$") and not KEYWORDS[name] then
		return name
	end
	local escaped = string.gsub(name, '[\\"%c]', function(character)
		return ESCAPES[character] or string.format("\\%03d", string.byte(character))
	end)
	return `["{escaped}"]`
end

-- "left door", "left_door" and "leftDoor" all give { "left", "door" }, with their casing kept.
-- Returns {} when nothing usable is left, e.g. for non-Latin names.
function Names.splitWords(name: string): { string }
	local spaced = string.gsub(name, "(%l)(%u)", "%1 %2")
	spaced = string.gsub(spaced, "(%d)(%u%l)", "%1 %2")
	spaced = string.gsub(spaced, "(%u)(%u%l)", "%1 %2")
	local words = {}
	for word in string.gmatch(spaced, "%w+") do
		table.insert(words, word)
	end
	return words
end

-- Joins two lists of words into a new one.
function Names.joinWords(first: { string }, second: { string }): { string }
	local result = table.clone(first)
	table.move(second, 1, #second, #result + 1, result)
	return result
end

function Names.formatWords(words: { string }, case: Case): string
	local parts = {}
	for index, word in words do
		if case == "PascalCase" or (case == "camelCase" and index > 1) then
			-- Only the first letter changes, so "HTTPServer" doesn't become "Httpserver".
			parts[index] = string.upper(string.sub(word, 1, 1)) .. string.sub(word, 2)
		elseif case == "UPPER_SNAKE_CASE" then
			parts[index] = string.upper(word)
		else
			parts[index] = string.lower(word)
		end
	end
	return table.concat(parts, if string.find(case, "_", 1, true) then "_" else "")
end

-- Like formatWords, but always gives a name that a type may have. `newClasses` are classes that
-- ClassData doesn't have yet.
function Names.formatTypeName(words: { string }, case: Case, newClasses: { [string]: boolean }): string
	local name = Names.formatWords(words, case)
	local className = Names.formatWords(words, "PascalCase")
	-- Classes are checked in every case, so a model named "Model" is ModelType and also model_type.
	if ClassData[className] or newClasses[className] or KEYWORDS[name] or BUILT_IN_TYPES[name] then
		name = Names.formatWords(Names.joinWords(words, { "Type" }), case)
	end
	return if string.match(name, "^%d") then `_{name}` else name
end

-- Car1, Car2, Car3 -> "Car". Names that don't match give the first one.
function Names.findShared(names: { string }): string
	local first = names[1]
	if #names == 1 then
		return first
	end
	local shared = string.gsub(first, NUMBERING, "")
	for _, name in names do
		if string.gsub(name, NUMBERING, "") ~= shared then
			return first
		end
	end
	return if shared == "" then first else shared
end

return Names
