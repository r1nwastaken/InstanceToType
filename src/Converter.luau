--!strict
-- Turns instances into Luau type code. Pure logic: touches nothing in the place and stores nothing.
--
-- Several objects become one type: children with the same name are merged, and whatever some of the
-- objects lack is marked with "?".

local ClassData = require("./ClassData")
local InstanceReader = require("./InstanceReader")
local MissingComment = require("./MissingComment")
local Names = require("./Names")

export type Options = {
	nameCase: Names.Case,
	includeAttributes: boolean,
	splitNestedTypes: boolean,
	useExport: boolean,
	-- Writes which selected objects lack something next to everything marked with "?".
	optionalComments: boolean,
	maxCharacters: number,
	-- Gives up as soon as the code is known to be too long, instead of finishing it.
	stopWhenTooLong: boolean,
}

export type Result = {
	-- Empty when the conversion gave up.
	code: string,
	tooLong: boolean,
	typeName: string,
	moduleName: string,
	-- Messages about children that share a name, and about names that can't be used in code.
	duplicates: { string },
	unnameable: { string },
}

-- Instances that are merged into one type.
type Group = {
	instances: { Instance },
	-- For each instance, the label of the selected object it came from.
	labels: { MissingComment.Label },
}

-- Children with the same name, one from each parent that has it.
type Child = {
	name: string,
	instances: { Instance },
	-- For each instance, the position of its parent in the group, from low to high.
	owners: { number },
}

type Attribute = {
	kinds: { string },
	owners: { number },
}

-- What a type is named after: the words of every name from the selected object down to this one.
type Path = {
	words: { string },
	-- Set when this object's name had no usable characters, so its class was used instead.
	nameless: Instance?,
}

-- Everything one conversion keeps track of.
type Context = {
	options: Options,
	types: { string },
	attributeTypes: { string },
	duplicates: { string },
	unnameable: { string },
	-- Nameless objects that already have a message.
	reported: { [Instance]: boolean },
	usedNames: { [string]: boolean },
	-- Classes that ClassData doesn't have yet: the ones no type may be named after, and all that were found.
	reservedClasses: { [string]: boolean },
	newClasses: { [string]: boolean },
	-- The number to try next for a name that's taken. Without it, thousands of equal names would
	-- each start counting from 2 again.
	nextNumber: { [string]: number },
	-- Characters written so far. Never more than the finished code will have.
	written: number,
}

local function countCharacters(text: string): number
	return utf8.len(text) or #text
end

local function shouldStop(context: Context): boolean
	return context.options.stopWhenTooLong and context.written > context.options.maxCharacters
end

local function declareType(context: Context, name: string, body: string): string
	return `{if context.options.useExport then "export " else ""}type {name} = {body}`
end

local function writeMissing(context: Context, group: Group, owners: { number }): string
	return if context.options.optionalComments then MissingComment.write(group.labels, owners) else ""
end

local function createPath(name: string, instances: { Instance }, parentWords: { string }): Path
	local words = Names.splitWords(name)
	local nameless = #words == 0
	if nameless then
		words = Names.splitWords(InstanceReader.getCommonClass(instances))
	end
	return {
		words = Names.joinWords(parentWords, words),
		nameless = if nameless then instances[1] else nil,
	}
end

-- Gives a type name that nothing else uses, adding a number when it's taken.
local function claimTypeName(context: Context, words: { string }, case: Names.Case, nameless: Instance?): string
	local base = Names.formatTypeName(words, case, context.reservedClasses)
	local name = base
	local number = context.nextNumber[base] or 2
	while context.usedNames[name] or context.reservedClasses[name] do
		name = `{base}{number}`
		number += 1
	end
	context.nextNumber[base] = number
	context.usedNames[name] = true

	if nameless and not context.reported[nameless] then
		context.reported[nameless] = true
		table.insert(
			context.unnameable,
			`{nameless:GetFullName()} has no Latin letters or digits in its name, used "{name}" for its type`
		)
	end
	return name
end

-- Groups the children of all parents by name, sorted. Reports names a single parent has twice.
local function collectChildren(context: Context, parents: { Instance }): { Child }
	local children: { Child } = {}
	local byName: { [string]: Child } = {}

	for owner, parent in parents do
		local counts: { [string]: number } = {}
		local repeated = {}
		for _, instance in InstanceReader.getChildren(parent) do
			local name = InstanceReader.getName(instance)
			if not name then
				continue
			end
			local count = (counts[name] or 0) + 1
			counts[name] = count
			if count == 1 then
				local child = byName[name]
				if not child then
					child = { name = name, instances = {}, owners = {} }
					byName[name] = child
					table.insert(children, child)
				end
				table.insert(child.instances, instance)
				table.insert(child.owners, owner)
			elseif count == 2 then
				table.insert(repeated, name)
			end
		end

		table.sort(repeated)
		for _, name in repeated do
			table.insert(
				context.duplicates,
				`{parent:GetFullName()} has {counts[name]} children named "{name}", used the first one`
			)
		end
	end

	table.sort(children, function(a: Child, b: Child)
		return a.name < b.name
	end)
	return children
end

local function getAttributeType(value: any): string
	local kind = typeof(value)
	if kind == "EnumItem" then
		-- Enum.Material.Wood -> Enum.Material
		return string.match(tostring(value), "^(Enum%.[%w_]+)%.") or "EnumItem"
	end
	return kind
end

-- Adds a separate type with the attributes of the group, if it has any.
local function addAttributes(context: Context, group: Group, path: Path)
	local names = {}
	local byName: { [string]: Attribute } = {}
	for owner, instance in group.instances do
		for name, value in InstanceReader.getAttributes(instance) do
			local attribute = byName[name]
			if not attribute then
				attribute = { kinds = {}, owners = {} }
				byName[name] = attribute
				table.insert(names, name)
			end
			table.insert(attribute.owners, owner)
			local kind = getAttributeType(value)
			if not table.find(attribute.kinds, kind) then
				table.insert(attribute.kinds, kind)
			end
		end
	end
	if #names == 0 then
		return
	end
	table.sort(names)

	local lines = { "{" }
	for _, name in names do
		local attribute = byName[name]
		table.sort(attribute.kinds)
		local kind = table.concat(attribute.kinds, " | ")
		if #attribute.owners < #group.instances then
			kind = if #attribute.kinds > 1 then `({kind})?` else `{kind}?`
		end
		table.insert(lines, `\t{Names.formatKey(name)}: {kind},{writeMissing(context, group, attribute.owners)}`)
	end
	table.insert(lines, "}")

	local words = Names.joinWords(path.words, { "Attributes" })
	local typeName = claimTypeName(context, words, context.options.nameCase, path.nameless)
	local code = declareType(context, typeName, table.concat(lines, "\n"))
	context.written += countCharacters(code)
	table.insert(context.attributeTypes, code)
end

-- The group for a child, where each instance keeps the label of its parent.
local function createChildGroup(group: Group, child: Child): Group
	local labels = {}
	for index, owner in child.owners do
		labels[index] = group.labels[owner]
	end
	return { instances = child.instances, labels = labels }
end

-- Adds the type of the group to `out`, piece by piece, and returns whether it has children.
-- All levels share one `out`, because joining the text at every level would copy it over and over.
local function writeGroup(context: Context, group: Group, path: Path, depth: number, out: { string }): boolean
	local className = InstanceReader.getCommonClass(group.instances)
	if not ClassData[className] and className ~= "Instance" then
		context.newClasses[className] = true
	end
	local children = collectChildren(context, group.instances)

	if context.options.includeAttributes then
		addAttributes(context, group, path)
	end
	context.written += #className
	table.insert(out, className)
	if #children == 0 then
		return false
	end

	local split = context.options.splitNestedTypes
	local indent = if split then "" else string.rep("\t", depth)
	context.written += #" & {\n}" + #indent
	table.insert(out, " & {\n")

	for _, child in children do
		if shouldStop(context) then
			break
		end
		local optional = #child.owners < #group.instances
		local key = Names.formatKey(child.name)
		local comment = writeMissing(context, group, child.owners)
		context.written += #indent + #"\t: ,\n" + countCharacters(key) + countCharacters(comment)
		table.insert(out, `{indent}\t{key}: `)

		local childGroup = createChildGroup(group, child)
		local childPath = createPath(child.name, child.instances, path.words)
		if split then
			-- A child with children of its own gets a named type, and only that name is written here.
			local childOut = {}
			local hasChildren = writeGroup(context, childGroup, childPath, depth + 1, childOut)
			local childType = table.concat(childOut)
			if hasChildren then
				local typeName = claimTypeName(context, childPath.words, "PascalCase", childPath.nameless)
				table.insert(context.types, declareType(context, typeName, childType))
				childType = typeName
			end
			table.insert(out, childType)
		else
			local start = #out + 1
			local hasChildren = writeGroup(context, childGroup, childPath, depth + 1, out)
			if optional and hasChildren then
				-- "?" has to apply to the whole type: (Folder & { ... })?
				out[start] = `({out[start]}`
				table.insert(out, ")")
			end
		end
		table.insert(out, `{if optional then "?" else ""},{comment}\n`)
	end
	table.insert(out, `{indent}}`)
	return true
end

-- Also returns the classes that ClassData doesn't have and that a type was named after.
local function convertOnce(
	instances: { Instance },
	options: Options,
	reservedClasses: { [string]: boolean }
): (Result, { [string]: boolean })
	local context: Context = {
		options = options,
		types = {},
		attributeTypes = {},
		duplicates = {},
		unnameable = {},
		reported = {},
		usedNames = {},
		reservedClasses = reservedClasses,
		newClasses = {},
		nextNumber = {},
		written = 0,
	}

	local names = {}
	for index, instance in instances do
		names[index] = instance.Name
	end
	local path = createPath(Names.findShared(names), instances, {})
	-- Claimed before anything else, so the main type always gets the name without a number.
	local typeName = claimTypeName(context, path.words, options.nameCase, path.nameless)

	local out = {}
	local group = { instances = instances, labels = MissingComment.createLabels(instances) }
	writeGroup(context, group, path, 0, out)

	local stopped = shouldStop(context)
	local code = ""
	if not stopped then
		table.insert(context.types, declareType(context, typeName, table.concat(out)))
		table.move(context.attributeTypes, 1, #context.attributeTypes, #context.types + 1, context.types)
		code = table.concat(context.types, "\n\n")
	end

	local clashes = {}
	for className in context.newClasses do
		if context.usedNames[className] then
			clashes[className] = true
		end
	end

	-- CarType, but not CarTypeType.
	local endsWithType = string.lower(path.words[#path.words]) == "type"
	return {
		code = code,
		tooLong = stopped or countCharacters(code) > options.maxCharacters,
		typeName = typeName,
		moduleName = if endsWithType
			then typeName
			else Names.formatWords(Names.joinWords(path.words, { "Type" }), options.nameCase),
		duplicates = context.duplicates,
		unnameable = context.unnameable,
	},
		clashes
end

local Converter = {}

function Converter.convert(instances: { Instance }, options: Options): Result
	assert(#instances > 0, "Nothing to convert")

	local result, clashes = convertOnce(instances, options, {})
	if next(clashes) then
		-- A type named after its own class would refer to itself. Which classes are new is only known
		-- at the end, so this starts over. That's rare: Roblox has to have added the class recently.
		result = convertOnce(instances, options, clashes)
	end
	return result
end

return Converter
