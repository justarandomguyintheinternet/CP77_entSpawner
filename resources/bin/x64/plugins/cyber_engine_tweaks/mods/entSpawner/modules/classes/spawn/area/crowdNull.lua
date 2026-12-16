local area = require("modules/classes/spawn/area/area")
local style = require("modules/ui/style")
local utils = require("modules/utils/core/utils")

---Class for worldCrowdNullAreaNode
---@class crowdNull : area
---@field disableAutodrive boolean
local crowdNull = setmetatable({}, { __index = area })

function crowdNull:new()
	local o = area.new(self)

    o.spawnListType = "files"
    o.dataType = "Crowd Null Area"
    o.spawnDataPath = "data/spawnables/area/crowdNull/"
    o.modulePath = "area/crowdNull"
    o.node = "worldCrowdNullAreaNode"
    o.description = "Prevents crowds from spawning in the area."
    o.previewNote = "Does not work in the editor."
    o.icon = IconGlyphs.AccountMultipleMinusOutline

    o.disableAutodrive = false

    setmetatable(o, { __index = self })
   	return o
end

function crowdNull:save()
    local data = area.save(self)

    data.disableAutodrive = self.disableAutodrive

    return data
end

function crowdNull:draw()
    -- Width set before area.draw, which only computes it when unset, so all labels share one column.
    if not self.maxPropertyWidth then
        self.maxPropertyWidth = utils.getTextMaxWidth({ "Visualize", "Outline Path", "Disable Autodrive" }) + 2 * ImGui.GetStyle().ItemSpacing.x + ImGui.GetCursorPosX()
    end

    area.draw(self)

    style.mutedText("Disable Autodrive")
    ImGui.SameLine()
    ImGui.SetCursorPosX(self.maxPropertyWidth)
    self.disableAutodrive, _ = style.trackedCheckbox(self.object, "##disableAutodrive", self.disableAutodrive)
    style.tooltip("Disables vehicle autodrive inside the area.")
end

function crowdNull:export()
    local data = area.export(self)
    data.type = "worldCrowdNullAreaNode"
    data.data.disableAutodrive = self.disableAutodrive

    return data
end

return crowdNull
