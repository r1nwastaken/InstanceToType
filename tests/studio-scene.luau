-- Paste into Studio's Command Bar. Makes ServerStorage.InstanceToTypeTest; delete that folder when done.
local function make(className, name, parent, attributes)
	local object = Instance.new(className)
	object.Name = name
	for key, value in attributes or {} do
		object:SetAttribute(key, value)
	end
	object.Parent = parent
	return object
end

local root = make("Folder", "InstanceToTypeTest", game:GetService("ServerStorage"))

local car1 = make("Model", "Car1", root, { Speed = 10, Owner = "Me" })
make("MeshPart", "Body", car1)
make("Part", "Left Door", car1)
make("Sound", "StartSound", make("Folder", "Engine", car1, { Power = 300 }))
make("Part", "Wing", make("Folder", "Spoiler", car1))

local car2 = make("Model", "Car2", root, { Speed = 20 })
make("Part", "Body", car2)
make("Part", "Left Door", car2)
make("Sound", "StartSound", make("Folder", "Engine", car2, { Power = 500 }))

make("Part", "Handle", make("Folder", "BlockbenchExport", root, { Version = 1 }))

local wheels = make("Model", "Wheels", root)
for _ = 1, 4 do
	make("Part", "Wheel", wheels)
end

make("Part", "Ручка", make("Model", "Машина", root))
make("TextLabel", "Size", make("Frame", "Frame", root))

local huge = make("Folder", "Huge", root)
for index = 1, 6000 do
	make("Folder", `Item{index}`, huge)
end
