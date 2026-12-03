local utils = require("modules/utils/core/utils")
local logger = require("modules/utils/core/logger")

---Minimum streaming of elevators. The game drops a lift's move order when the target floor marker is
---not streamed in, and removes the lift itself once the player leaves its streaming distance.
local elevatorStreaming = {}

---Distance kept beyond the furthest floor, so the lift is loaded before the player reaches a terminal.
elevatorStreaming.margin = 50

local LIFT_CONTROLLER_CLASS = "LiftControllerPS"
local ELEVATOR_FLOOR_CONTROLLER_CLASS = "ElevatorFloorTerminalControllerPS"
local AXES = { "x", "y", "z" }

---@class elevatorStreamingNode
---@field node table Exported node.
---@field sector table Exported sector holding the node.

---@param sectors table[]
---@return table<string, elevatorStreamingNode> nodes NodeRef hash -> node.
local function mapNodesByHash(sectors)
    local result = {}

    for _, sector in ipairs(sectors or {}) do
        for _, node in ipairs(sector.nodes or {}) do
            local nodeRef = node.nodeRef
            if type(nodeRef) == "string" and nodeRef ~= "" and node.position then
                result[utils.nodeRefStringToHashString(nodeRef)] = { node = node, sector = sector }
            end
        end
    end

    return result
end

---@param terminal table Exported floor terminal node.
---@return string? hash NodeRef hash of the floor marker.
local function getFloorMarkerHash(terminal)
    local chunks = utils.getNestedValue(terminal, { "data", "instanceData", "Data", "buffer", "Data", "Chunks" })

    for _, chunk in ipairs(type(chunks) == "table" and chunks or {}) do
        local marker = utils.getNestedValue(chunk, { "persistentState", "Data", "elevatorFloorSetup", "floorMarker" })
        local value = type(marker) == "table" and tostring(marker["$value"] or "") or ""

        if value ~= "" and value ~= "0" then
            return marker["$storage"] == "string" and utils.nodeRefStringToHashString(value) or value
        end
    end

    return nil
end

---@param lift table Device entry of the lift.
---@param devices table<string, table>
---@param nodes table<string, elevatorStreamingNode>
---@return elevatorStreamingNode[] parts Lift, floor terminals and floor markers.
local function collectParts(lift, devices, nodes)
    local parts = { nodes[tostring(lift.hash)] }

    for _, childHash in ipairs(lift.children or {}) do
        local device = devices[childHash]
        local terminal = nodes[childHash]

        if terminal and device and device.className == ELEVATOR_FLOOR_CONTROLLER_CLASS then
            table.insert(parts, terminal)

            local markerHash = getFloorMarkerHash(terminal.node)
            if markerHash and nodes[markerHash] then
                table.insert(parts, nodes[markerHash])
            end
        end
    end

    return parts
end

---Raises a node's streaming distance to reach every part from its streaming reference point.
---@param node table
---@param parts elevatorStreamingNode[]
---@return boolean raised
local function raiseRange(node, parts)
    local origin = node.streamingRefPoint or node.position
    local required = 0

    for _, part in ipairs(parts) do
        local p = part.node.position
        required = math.max(required, math.sqrt((p.x - origin.x) ^ 2 + (p.y - origin.y) ^ 2 + (p.z - origin.z) ^ 2))
    end
    required = math.ceil(required + elevatorStreaming.margin)

    if (tonumber(node.primaryRange) or 0) >= required then
        return false
    end

    node.primaryRange = required
    node.secondaryRange = required * 0.85

    return true
end

---Grows a sector's streaming box to contain every part.
---@param sector table
---@param parts elevatorStreamingNode[]
---@return boolean grown
local function growBox(sector, parts)
    if not sector.min or not sector.max then return false end

    local grown = false
    for _, part in ipairs(parts) do
        for _, axis in ipairs(AXES) do
            local low = part.node.position[axis] - elevatorStreaming.margin
            local high = part.node.position[axis] + elevatorStreaming.margin

            if sector.min[axis] > low then
                sector.min[axis] = low
                grown = true
            end
            if sector.max[axis] < high then
                sector.max[axis] = high
                grown = true
            end
        end
    end

    return grown
end

---Raises the streaming distance of each lift, its floor terminals and its floor markers, and grows
---their sectors' boxes, so all of them stay loaded from any floor. Larger values are kept.
---@param project table Export project (`sectors`, `devices`).
function elevatorStreaming.apply(project)
    local devices = project.devices or {}
    local nodes = nil

    for hash, device in pairs(devices) do
        if device.className == LIFT_CONTROLLER_CLASS then
            nodes = nodes or mapNodesByHash(project.sectors)

            local parts = nodes[hash] and collectParts(device, devices, nodes) or {}
            if #parts > 1 then
                local raised, grown = 0, 0
                local seenSectors = {}

                for _, part in ipairs(parts) do
                    if raiseRange(part.node, parts) then
                        raised = raised + 1
                    end
                    if not seenSectors[part.sector] then
                        seenSectors[part.sector] = true
                        if growBox(part.sector, parts) then
                            grown = grown + 1
                        end
                    end
                end

                if raised > 0 or grown > 0 then
                    logger:info(string.format("[Elevator Streaming] \"%s\": raised the streaming distance of %d node(s) and grew %d sector box(es) to cover all floors", tostring(nodes[hash].node.name), raised, grown))
                end
            end
        end
    end
end

return elevatorStreaming
