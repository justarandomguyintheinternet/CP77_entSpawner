local style = require("modules/ui/style")
local chunkMask = require("modules/utils/data/chunkMask")
local componentUI = require("modules/utils/ui/componentUI")
local builder = require("modules/utils/game/entityBuilder")

---Chunk mask selector for mesh components in Entity Instance Data, after WolvenKit's chunk mask editor:
---a combo listing the visible chunks, a checkbox per chunk, and the raw `Uint64` value.
local chunkMaskUI = {}

---Raw value being typed, per widget id, committed when the field is left.
---@type table<string, string>
local rawInputs = {}

---Chunk material names of the component's mesh, for its current appearance.
---@param component table? Default component data
---@param componentChanges table?
---@return string[]? materials One per chunk; nil while the mesh loads or if it cannot be read
function chunkMaskUI.getChunkMaterials(component, componentChanges)
    if type(component) ~= "table" then return nil end

    local meshPath = tostring(componentUI.getValue(component, componentChanges, { "mesh", "DepotPath", "$value" }) or "")
    if meshPath == "" or meshPath == "0" then return nil end

    local info = builder.getMeshChunks(meshPath)
    if not info or #info.names == 0 then return nil end

    local appearance = tostring(componentUI.getValue(component, componentChanges, { "meshAppearance", "$value" }) or "")
    local materials = info.materials[appearance] or info.materials[info.names[1]]
    if not materials or #materials == 0 then return nil end

    return materials
end

---@param id string ImGui id, starting with `##`
---@param value any Current mask, decimal string
---@param chunkMaterials string[]? Material of each chunk, its length is the chunk count; nil lists all 64 bits
---@param width number?
---@return string? newValue Decimal string, when the mask was changed
function chunkMaskUI.draw(id, value, chunkMaterials, width)
    local raw = tostring(value or ""):gsub("ULL$", "")
    local mask = chunkMask.parse(raw)
    local current = mask or chunkMask.parse(chunkMask.all)
    local count = chunkMaterials and math.min(#chunkMaterials, chunkMask.bitCount) or chunkMask.bitCount
    local preview = mask and chunkMask.describe(mask, count) or ("Invalid: " .. raw)
    local newMask = nil

    ImGui.SetNextItemWidth((width or 200) * style.viewSize)
    ImGui.SetNextWindowSizeConstraints(1, 1, 450 * style.viewSize, 420 * style.viewSize)
    if ImGui.BeginCombo(id, preview) then
        style.pushButtonNoBG(true)
        if ImGui.Button(IconGlyphs.PlusBoxMultipleOutline .. id .. "all") then
            newMask = chunkMask.parse(chunkMask.all)
        end
        style.tooltip("Show all chunks")
        ImGui.SameLine()
        if ImGui.Button(IconGlyphs.MinusBoxMultipleOutline .. id .. "none") then
            newMask = chunkMask.parse(chunkMask.none)
        end
        style.tooltip("Hide all chunks")
        ImGui.SameLine()
        if ImGui.Button(IconGlyphs.SwapHorizontal .. id .. "invert") then
            newMask = current
            for i = 0, count - 1 do
                newMask = chunkMask.set(newMask, i, not chunkMask.isSet(current, i))
            end
        end
        style.tooltip("Invert the chunks")
        style.pushButtonNoBG(false)

        ImGui.SameLine()
        ImGui.SetNextItemWidth(170 * style.viewSize)
        local typed, changed = style.inputText(id .. "raw", rawInputs[id] or raw, 32)
        if changed then
            rawInputs[id] = typed
        end
        if ImGui.IsItemDeactivated() then
            local parsed = rawInputs[id] and chunkMask.parse(rawInputs[id])
            if parsed and chunkMask.format(parsed) ~= raw then
                newMask = parsed
            end
            rawInputs[id] = nil
        end
        style.tooltip("Raw Uint64 value, one bit per chunk")

        if not chunkMaterials then
            style.mutedText("Chunk count unknown, all 64 bits are listed.")
        end
        ImGui.Separator()

        local shiftDown = ImGui.IsKeyDown(ImGuiKey.LeftShift) or ImGui.IsKeyDown(ImGuiKey.RightShift)
        for i = 0, count - 1 do
            local state, toggled = ImGui.Checkbox(tostring(i) .. id .. "chunk" .. i, chunkMask.isSet(current, i))
            if chunkMaterials and chunkMaterials[i + 1] then
                ImGui.SameLine()
                style.mutedText(chunkMaterials[i + 1])
            end

            if toggled then
                if shiftDown then
                    newMask = chunkMask.parse(state and chunkMask.all or chunkMask.none)
                else
                    newMask = chunkMask.set(current, i, state)
                end
            end
        end

        ImGui.EndCombo()
    else
        rawInputs[id] = nil
    end
    style.tooltip("chunkMask (Uint64): " .. raw .. "\nOne bit per mesh chunk, a cleared bit hides the chunk.\nShift-click a chunk to set every chunk.")

    return newMask and chunkMask.format(newMask) or nil
end

return chunkMaskUI
