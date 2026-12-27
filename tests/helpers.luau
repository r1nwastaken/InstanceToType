--!nocheck
-- Shared by all tests.
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local helpers = {}
local failures = 0

function helpers.make(className, name, children)
	local object = roblox.Instance.new(className)
	object.Name = name
	for _, child in children or {} do
		child.Parent = object
	end
	return object
end

-- Converter options with no limit and everything optional turned off, except for `changes`.
function helpers.options(changes)
	local options = {
		nameCase = "PascalCase",
		includeAttributes = false,
		splitNestedTypes = false,
		useExport = true,
		optionalComments = false,
		maxCharacters = 1e9,
		stopWhenTooLong = false,
	}
	for name, value in changes or {} do
		options[name] = value
	end
	return options
end

function helpers.fail(message)
	failures += 1
	-- The first few say enough when thousands of random rounds fail.
	if failures <= 20 then
		print(`FAIL {message}`)
	end
end

function helpers.expect(label, got, expected)
	if got == expected then
		print(`ok   {label}`)
	else
		helpers.fail(`{label}: expected {expected}, got {got}`)
	end
end

-- Has to be the last call of a test.
function helpers.finish()
	print(if failures == 0 then "All passed" else `{failures} failed`)
	process.exit(if failures == 0 then 0 else 1)
end

return helpers
