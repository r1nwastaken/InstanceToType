--!strict
-- Writes the "-- missing in Car3" comments next to optional types.

-- What an object is called in a comment, or false when no name would tell it apart from the others.
export type Label = string | false

-- A comment names this many objects before it only counts the rest.
local MAX_NAMES = 3

local MissingComment = {}

-- Uses each object's name, or its full path when several objects share that name.
function MissingComment.createLabels(instances: { Instance }): { Label }
	local labels: { Label } = table.create(#instances, false :: Label)

	local function useWhereUnique(getText: (Instance) -> string)
		local texts = {}
		local counts: { [string]: number } = {}
		for index, instance in instances do
			-- A line break would end the comment and leave broken code behind it.
			local text = string.gsub(getText(instance), "%c", " ")
			texts[index] = text
			counts[text] = (counts[text] or 0) + 1
		end
		for index, text in texts do
			if not labels[index] and counts[text] == 1 and string.find(text, "%S") then
				labels[index] = text
			end
		end
	end

	useWhereUnique(function(instance)
		return instance.Name
	end)
	useWhereUnique(function(instance)
		return instance:GetFullName()
	end)
	return labels
end

-- `owners` are the positions in `labels` that do have the thing, from low to high.
-- Returns "" when nobody lacks it.
function MissingComment.write(labels: { Label }, owners: { number }): string
	local missing = #labels - #owners
	if missing == 0 then
		return ""
	end

	local names = {}
	local nextOwner = 1
	for index, label in labels do
		if #names == MAX_NAMES then
			break
		elseif owners[nextOwner] == index then
			nextOwner += 1
		elseif label then
			table.insert(names, label)
		else
			return ` -- missing in {missing} of {#labels}`
		end
	end

	local rest = missing - #names
	return ` -- missing in {table.concat(names, ", ")}{if rest > 0 then ` and {rest} more` else ""}`
end

return MissingComment
