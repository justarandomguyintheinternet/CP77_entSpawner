local spawnable = require("modules/classes/spawn/spawnable")
local visualized = require("modules/classes/spawn/visualized")
local style = require("modules/ui/style")
local utils = require("modules/utils/core/utils")
local visualizer = require("modules/utils/preview/visualizer")

---Class for connected markers (Not a node, meta class used for area outlines and splines)
---@class connectedMarker : visualized
---@field protected previewed boolean
---@field protected connectorApp string
---@field protected markerApp string
---@field protected previewText string
local connectedMarker = setmetatable({}, { __index = visualized })

function connectedMarker:new()
	local o = visualized.new(self)

    o.previewed = true
    o.previewText = ""
    o.connectorApp = "blue"
    o.markerApp = "blue"

    o.streamingMultiplier = 10
    o.primaryRange = 350
    o.noExport = true

    setmetatable(o, { __index = self })
   	return o
end

function connectedMarker:onAssemble(entity)
    spawnable.onAssemble(self, entity)

    local transform = self:getTransform()

    local component = entMeshComponent.new()
    component.name = "mesh"
    component.mesh = ResRef.FromString("base\\spawner\\cube_aligned.mesh")
    component.visualScale = Vector3.new(transform.scale.x, 0.005, transform.scale.z / 2)
    component.meshAppearance = self.connectorApp
    component.isEnabled = self.previewed

    local localTransform = WorldTransform.new()
    localTransform:SetOrientationEuler(EulerAngles.new(0, transform.rotation.pitch, transform.rotation.yaw))
    component.localTransform = localTransform
    entity:AddComponent(component)

    local marker = entMeshComponent.new()
    marker.name = "marker"
    marker.mesh = ResRef.FromString("base\\environment\\ld_kit\\marker.mesh")
    marker.meshAppearance = self.markerApp
    marker.visualScale = Vector3.new(0.005, 0.005, 0.005)
    marker.isEnabled = self.previewed
    entity:AddComponent(marker)

    visualizer.setArrowScale(entity, self:getScaledArrowSize())

    self:midAssemble()

    for _, neighbor in pairs(self:getNeighbors().neighbors) do
        neighbor:updateTransform(oldParent)
    end
end

function connectedMarker:midAssemble() end

function connectedMarker:spawn()
    self.rotation = EulerAngles.new(0, 0, 0)
    spawnable.spawn(self)
end

function connectedMarker:save()
    return visualized.save(self)
end

function connectedMarker:onParentChanged(oldParent)
    if self.object.parent then
        self:update()
    end

    local oldNeighbors = self:getNeighbors(oldParent)
    for _, neighbor in pairs(oldNeighbors.neighbors) do
        neighbor:updateTransform(neighbor.object.parent)
    end
end

function connectedMarker:update()
    self.rotation = EulerAngles.new(0, 0, 0)

    self:updateTransform(self.object.parent)

    for _, neighbor in pairs(self:getNeighbors().neighbors) do
        neighbor:updateTransform(neighbor.object.parent)
    end
end

function connectedMarker:getTransformUIConfig()
    return {
        showRotation = false
    }
end

function connectedMarker:getNeighbors(parent)
    return { neighbors = {}, selfIndex = 1, previous = {}, nxt = {} }
end

function connectedMarker:getTransform(parent)
    return {
        scale = { x = 0.005, y = 0.005, z = 0.005 },
        rotation = { roll = 0, pitch = 0, yaw = 0 },
    }
end

---Use getTransform, then update the mesh
function connectedMarker:updateTransform(parent) end

function connectedMarker:getSize()
    return { x = 0.1, y = 0.1, z = 0.6 }
end

function connectedMarker:getBBox()
    return {
        min = { x = -0.075, y = -0.075, z = 0 },
        max = { x = 0.075, y = 0.075, z = self:getSize().z }
    }
end

-- Needed for dropToSurface, uses this and size to get bbox
function connectedMarker:getCenter()
    local position = Vector4.new(self.position.x, self.position.y, self.position.z, 1)
    position.z = position.z + self:getSize().z / 2

    return position
end

function connectedMarker:setPreview(state, syncNeighbors, visited)
    if syncNeighbors == nil then
        syncNeighbors = true
    end

    visited = visited or {}
    if visited[self] then
        return
    end
    visited[self] = true

    self.previewed = state
    local entity = self:getEntity()

    if entity then
        entity:FindComponentByName("mesh"):Toggle(self.previewed)
        entity:FindComponentByName("marker"):Toggle(self.previewed)
    end

    if not syncNeighbors then
        return
    end

    for _, neighbor in pairs(self:getNeighbors().neighbors or {}) do
        if neighbor and type(neighbor.setPreview) == "function" then
            neighbor:setPreview(state, true, visited)
        end
    end
end

function connectedMarker:calculateIntersection(origin, ray)
    return spawnable.calculateIntersection(self, origin, ray)
end

function connectedMarker:draw()
    if not self.maxPropertyWidth then
        self.maxPropertyWidth = utils.getTextMaxWidth({ self.previewText }) + 2 * ImGui.GetStyle().ItemSpacing.x + ImGui.GetCursorPosX()
    end

    self:drawPreviewCheckbox(self.previewText, self.maxPropertyWidth)
end

function connectedMarker:getGroupedProperties()
    local properties = {}

    properties["visualization"] = {
		name = "Visualization",
        id = self.dataType,
		data = {},
		draw = function(_, entries)
            ImGui.Text(self.dataType)

            ImGui.SameLine()

            ImGui.PushID(self.dataType)

			if ImGui.Button("Off") then
				for _, entry in ipairs(entries) do
                    if entry.spawnable.node == self.node then
                        entry.spawnable:setPreview(false)
                    end
				end
			end

            ImGui.SameLine()

            if ImGui.Button("On") then
				for _, entry in ipairs(entries) do
                    if entry.spawnable.node == self.node then
                        entry.spawnable:setPreview(true)
                    end
				end
			end

            ImGui.PopID()
		end,
		entries = { self.object }
	}

    return properties
end

function connectedMarker:getProperties()
    local properties = {}
    table.insert(properties, {
        id = self.node,
        name = self.dataType,
        defaultHeader = true,
        draw = function()
            self:draw()
        end
    })
    return properties
end

return connectedMarker
