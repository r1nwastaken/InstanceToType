--!strict
-- Reads instances safely. Plugins aren't allowed to read some objects inside `game`, and touching
-- one throws an error, so those are treated as if they weren't there.

local ClassData = require("./ClassData")

local function try<T>(read: () -> T, fallback: T): T
	local ok, result = pcall(read)
	return if ok then result else fallback
end

local InstanceReader = {}

-- Returns nil for an object that can't be read.
function InstanceReader.getName(instance: Instance): string?
	return try(function(): string?
		return if instance.ClassName then instance.Name else nil
	end, nil)
end

function InstanceReader.getChildren(instance: Instance): { Instance }
	return try(function()
		return instance:GetChildren()
	end, {})
end

function InstanceReader.getAttributes(instance: Instance): { [string]: any }
	return try(function(): { [string]: any }
		return instance:GetAttributes()
	end, {})
end

-- The closest class that every instance belongs to: Part and MeshPart give "BasePart".
function InstanceReader.getCommonClass(instances: { Instance }): string
	local function isShared(className: string): boolean
		for _, instance in instances do
			if instance.ClassName ~= className and not instance:IsA(className :: any) then
				return false
			end
		end
		return true
	end

	local className: string? = instances[1].ClassName
	while className do
		if isShared(className) then
			return className
		end
		className = ClassData[className]
	end
	return "Instance"
end

return InstanceReader
