local style = require("modules/ui/style")
local settings = require("modules/utils/core/settings")
local utils = require("modules/utils/core/utils")
local poses = require("modules/utils/data/poses")
local posePreview = require("modules/utils/preview/posePreview")

---The "Animations (preview only)" section of NPC entity records in the Spawned tab.
local posePanel = {}

local ORIGINS = {
    { key = "base", idSuffix = "Base" },
    { key = "plDlc", idSuffix = "PlDlc" },
    { key = "modded", idSuffix = "Modded" }
}

local LIST_HEIGHT = 320

---Second chip on AMM-format animations, which play through the pack's own workspot.
---@type PathOriginTagInfo
local AMM_TAG = { label = "AMM", tag = "AMM", color = 0xFF9E4BE8 }

---@return number
local function getAmmChipWidth()
    return math.max(style.getPathOriginChipMaxWidth(), ImGui.CalcTextSize(AMM_TAG.tag) + 14 * style.viewSize)
end

---Origin chip, then the AMM chip on AMM-format animsets.
---@param animset PoseAnimset
local function drawAnimsetChips(animset)
    local height = ImGui.GetTextLineHeight()
    style.drawPathOriginTagChip(style.pathOriginTagInfo[animset.origin], style.getPathOriginChipMaxWidth(), height)
    ImGui.SameLine()

    if animset.device then
        style.drawPathOriginTagChip(AMM_TAG, getAmmChipWidth(), height)
        ImGui.SameLine()
    end
end

---@class PoseRow
---@field folder table? Folder or animset node.
---@field animset PoseAnimset?
---@field clip PoseClip?
---@field rigKey string?
---@field depth integer

---@param record table
---@return table
local function getState(record)
    if not record.poseUI then
        record.poseUI = { search = "", open = {}, cacheKey = nil, flat = {}, tree = nil, rows = nil, rigs = {}, rigsFor = nil }
    end
    return record.poseUI
end

---@param ms integer
---@return string
local function formatDuration(ms)
    if not ms then return "" end
    return string.format("%.1f s", ms / 1000)
end

---@return table<string, boolean>
local function getOrigins()
    if type(settings.posePreviewOrigins) ~= "table" then
        settings.posePreviewOrigins = { base = true, plDlc = true, modded = true }
    end
    return settings.posePreviewOrigins
end

---@param state table
---@param entity entEntity
local function refreshRigs(state, entity)
    local hash = tostring(entity:GetEntityID().hash)
    local version = poses.getVersion()
    if state.rigsFor ~= hash or state.rigsVersion ~= version then
        state.rigs = poses.getEntityRigs(entity)
        state.rigsFor = hash
        state.rigsVersion = version
    end
end

---Rebuilds the filtered clip list when the query, origins, rigs or modded data change.
---@param state table
local function refreshFlat(state)
    local origins = getOrigins()
    local key = table.concat(state.rigs, ",") .. "|" .. state.search .. "|"
        .. tostring(origins.base) .. tostring(origins.plDlc) .. tostring(origins.modded) .. "|" .. poses.getVersion()
    if state.cacheKey == key then return end

    state.cacheKey = key
    state.tree = nil
    state.rows = nil

    local flat = {}
    local query = state.search
    for _, rigKey in ipairs(state.rigs) do
        for _, animset in ipairs(poses.getAnimsets(rigKey)) do
            if origins[animset.origin] then
                local pathMatch = query ~= "" and utils.matchSearch(animset.tree, query)
                for _, clip in ipairs(animset.clips) do
                    if query == "" or pathMatch or utils.matchSearch(clip.label and (clip.label .. " " .. clip.name) or clip.name, query) then
                        flat[#flat + 1] = { animset = animset, clip = clip, rigKey = rigKey, depth = 0, label = clip.label or clip.name }
                    end
                end
            end
        end
    end

    table.sort(flat, function (a, b)
        if a.label ~= b.label then return a.label:lower() < b.label:lower() end
        return a.animset.key < b.animset.key
    end)
    state.flat = flat
end

---@param state table
---@return table root
local function buildTree(state)
    if state.tree then return state.tree end

    local root = { key = "", label = "", children = {}, order = {}, clips = {} }
    for _, row in ipairs(state.flat) do
        local node = root
        local key = ""
        for segment in row.animset.tree:gmatch("[^\\]+") do
            key = key .. "\\" .. segment:lower()
            local child = node.children[key]
            if not child then
                child = { key = key, label = segment, children = {}, order = {}, clips = {} }
                node.children[key] = child
                node.order[#node.order + 1] = key
            end
            node = child
        end
        node.animset = row.animset
        node.clips[#node.clips + 1] = row
    end

    local function sortNode(node)
        table.sort(node.order, function (a, b) return node.children[a].label:lower() < node.children[b].label:lower() end)
        table.sort(node.clips, function (a, b) return a.label:lower() < b.label:lower() end)
        for _, childKey in ipairs(node.order) do
            sortNode(node.children[childKey])
        end
    end
    sortNode(root)

    state.tree = root
    return root
end

---@param state table
---@param key string
---@return boolean
local function isOpen(state, key)
    local open = state.open[key]
    if open == nil then
        return state.search ~= ""
    end
    return open
end

---@param state table
---@param node table
---@param depth integer
---@param rows PoseRow[]
local function appendRows(state, node, depth, rows)
    for _, childKey in ipairs(node.order) do
        local child = node.children[childKey]
        rows[#rows + 1] = { folder = child, depth = depth }
        if isOpen(state, child.key) then
            appendRows(state, child, depth + 1, rows)
        end
    end

    for _, row in ipairs(node.clips) do
        rows[#rows + 1] = { animset = row.animset, clip = row.clip, rigKey = row.rigKey, depth = depth, label = row.label }
    end
end

---@param state table
---@return PoseRow[]
local function getTreeRows(state)
    if not state.rows then
        state.rows = {}
        appendRows(state, buildTree(state), 0, state.rows)
    end
    return state.rows
end

---@param state table
---@param node table
---@param open boolean
local function setOpenRecursive(state, node, open)
    for _, childKey in ipairs(node.order) do
        state.open[childKey] = open
        setOpenRecursive(state, node.children[childKey], open)
    end
end

---@param node table
---@return integer
local function countClips(node)
    if node.clipCount then return node.clipCount end
    local count = #node.clips
    for _, childKey in ipairs(node.order) do
        count = count + countClips(node.children[childKey])
    end
    node.clipCount = count
    return count
end

---@param row PoseRow
---@return string
local function clipTooltip(row)
    local animset = row.animset
    local lines = { row.clip.label and string.format("%s (%s)", row.clip.label, row.clip.name) or row.clip.name }
    if animset.pack then
        lines[#lines + 1] = string.format("Pack: %s, by %s", animset.pack.name, animset.pack.modder)
        lines[#lines + 1] = animset.pack.file and ("File: data/poses/" .. animset.pack.file) or "From AMM's pose packs"
    end
    if animset.device then
        lines[#lines + 1] = "Entity: " .. animset.device.ent
        lines[#lines + 1] = "AMM format: played through the pack's own workspot (Loop does not apply)"
    else
        lines[#lines + 1] = "Animset: " .. animset.path
        lines[#lines + 1] = "Duration: " .. formatDuration(row.clip.ms)
    end
    lines[#lines + 1] = "Rig: " .. poses.getRigLabel(row.rigKey)
    if row.clip.rootMotion then
        lines[#lines + 1] = "Root motion: previewed in place"
    end
    return table.concat(lines, "\n")
end

---@param record table
---@param row PoseRow
---@param index integer
---@param label string
local function drawClipRow(record, row, index, label)
    local request = posePreview.getRequest(record)
    local selected = request ~= nil and request.animset == row.animset and request.clip == row.clip

    drawAnimsetChips(row.animset)

    local durationText = formatDuration(row.clip.ms)
    local durationWidth = ImGui.CalcTextSize(durationText)
    local available = ImGui.GetContentRegionAvail()

    -- CET's Selectable returns the selection state, not the click.
    ImGui.Selectable(label .. "##poseClip" .. index, selected, ImGuiSelectableFlags.None, math.max(available - durationWidth - 8 * style.viewSize, 1), 0)
    if ImGui.IsItemClicked(ImGuiMouseButton.Left) then
        posePreview.play(record, { animset = row.animset, clip = row.clip, rigKey = row.rigKey, loop = settings.posePreviewLoop ~= false })
    end
    if ImGui.IsItemHovered() then
        style.tooltip(clipTooltip(row))
    end

    ImGui.SameLine()
    style.mutedText(durationText)
end

---@param state table
---@param row PoseRow
---@param index integer
local function drawFolderRow(state, row, index)
    local node = row.folder
    local open = isOpen(state, node.key)
    local icon = open and IconGlyphs.ChevronDown or IconGlyphs.ChevronRight
    local kindIcon = node.animset and IconGlyphs.FilmstripBoxMultiple or (open and IconGlyphs.FolderOpenOutline or IconGlyphs.FolderOutline)

    if node.animset then
        drawAnimsetChips(node.animset)
    end

    ImGui.Selectable(string.format("%s %s %s (%d)##poseFolder%d", icon, kindIcon, node.label, countClips(node), index), false)
    if ImGui.IsItemClicked(ImGuiMouseButton.Left) then
        state.open[node.key] = not open
        state.rows = nil
    end
    if node.animset and ImGui.IsItemHovered() then
        style.tooltip(node.animset.path)
    end
end

---@param record table
---@param state table
local function drawResults(record, state)
    local rows = settings.posePreviewTree and getTreeRows(state) or state.flat
    if #rows == 0 then
        style.mutedText(state.search ~= "" and "No animation matches the search" or "No animation for this rig with the selected origins")
        return
    end

    local indentSpacing = ImGui.GetStyle().IndentSpacing
    local rowHeight = ImGui.GetTextLineHeightWithSpacing()

    ImGui.BeginChild("##poseList", 0, LIST_HEIGHT * style.viewSize, true)
    local clipper = ImGuiListClipper.new()
    clipper:Begin(#rows, rowHeight)
    while clipper:Step() do
        for i = clipper.DisplayStart + 1, clipper.DisplayEnd do
            local row = rows[i]
            local indent = row.depth * indentSpacing
            if indent > 0 then ImGui.Indent(indent) end

            if row.folder then
                drawFolderRow(state, row, i)
            else
                drawClipRow(record, row, i, row.label or row.clip.name)
            end

            if indent > 0 then ImGui.Unindent(indent) end
        end
    end
    ImGui.EndChild()
end

---@param record table
local function drawPlaybackRow(record)
    local request = posePreview.getRequest(record)
    local phase = posePreview.getPhase(record)

    style.mutedText("Playing")
    ImGui.SameLine()

    if not request then
        style.mutedText("None, pick an animation below")
        return
    end

    drawAnimsetChips(request.animset)
    ImGui.Text(request.clip.label or request.clip.name)
    style.tooltip(request.clip.name .. "\n" .. request.animset.path)
    if phase and phase ~= "playing" then
        ImGui.SameLine()
        style.mutedText("(" .. phase .. "...)")
    end

    ImGui.SameLine()
    style.pushButtonNoBG(true)
    if ImGui.Button(IconGlyphs.Replay .. "##poseReplay") then
        posePreview.play(record, request)
    end
    style.tooltip("Play again")
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.Stop .. "##poseStop") then
        posePreview.stop(record)
    end
    style.tooltip("Stop the preview")
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.ContentCopy .. "##poseCopy") then
        ImGui.SetClipboardText(request.clip.name)
    end
    style.tooltip("Copy animation name")
    style.pushButtonNoBG(false)
end

---@param icon string
---@return number
local function getIconButtonWidth(icon)
    return ImGui.CalcTextSize(icon) + ImGui.GetStyle().FramePadding.x * 2
end

---Continues the line so that `width` pixels end at the right of the content region, which accounts for the
---properties panel's indent and scrollbar. Stays in place when the line is too narrow.
---@param width number
local function sameLineRightAligned(width)
    ImGui.SameLine()
    local available = ImGui.GetContentRegionAvail()
    ImGui.SetCursorPosX(ImGui.GetCursorPosX() + math.max(0, available - width))
end

---@param state table
---@return boolean changed
local function drawToolbar(state)
    local changed

    state.search, changed = style.drawSearchFilterRow("##poseSearch", state.search, { width = 220, hint = "Search animation or animset..." })

    sameLineRightAligned(getIconButtonWidth(IconGlyphs.FileTreeOutline))
    local treeChanged
    settings.posePreviewTree, treeChanged = style.toggleButton(IconGlyphs.FileTreeOutline .. "##poseTreeToggle", settings.posePreviewTree == true)
    if treeChanged then settings.save() end
    style.tooltip("Toggle hierarchy tree")

    ImGui.AlignTextToFramePadding()
    style.mutedText("Origin")
    local origins = getOrigins()
    for _, option in ipairs(ORIGINS) do
        ImGui.SameLine()
        local tagInfo = style.pathOriginTagInfo[option.key]
        local optionChanged
        origins[option.key], optionChanged = ImGui.Checkbox(tagInfo.label .. "##poseOrigin" .. option.idSuffix, origins[option.key] == true)
        if option.key == "modded" then
            style.tooltip("Pose packs: .lua files in data/poses/ (World Builder or AMM format), and the pose packs AMM has loaded.")
        elseif tagInfo.tooltip then
            style.tooltip(tagInfo.tooltip)
        end
        if optionChanged then settings.save() end
    end

    sameLineRightAligned(ImGui.CalcTextSize("Loop") + ImGui.GetStyle().ItemSpacing.x + getIconButtonWidth(IconGlyphs.Repeat))
    style.mutedText("Loop")
    ImGui.SameLine()
    local loopChanged
    settings.posePreviewLoop, loopChanged = style.toggleButton(IconGlyphs.Repeat .. "##poseLoop", settings.posePreviewLoop ~= false)
    if loopChanged then settings.save() end
    style.tooltip("Loop the clip. Off, the NPC plays it once and leaves the pose.\nApplies to the next animation played.")

    return changed
end

---@param record table
function posePanel.draw(record)
    if not posePreview.isAvailable() then
        style.styledTextWrapped("World Builder Tools plugin missing or outdated for this game version: only AMM pose packs can be played.", style.warnColor)
    end

    local entity = record:getEntity()
    if not entity then
        ImGui.Text("Entity not spawned")
        return
    end

    local state = getState(record)
    poses.ensureModdedLoaded()
    refreshRigs(state, entity)

    drawPlaybackRow(record)
    drawToolbar(state)

    if #state.rigs == 0 then
        style.mutedText("No known animation for this NPC's rig.")
        return
    end

    refreshFlat(state)

    local moddedState = poses.getModdedState()
    style.mutedText(string.format("%d animations", #state.flat))
    if moddedState.pending > 0 then
        ImGui.SameLine()
        style.mutedText(string.format("(loading pose packs: %d)", moddedState.pending))
    end
    ImGui.SameLine()
    style.mutedText(IconGlyphs.InformationOutline)
    style.tooltip(string.format("Pose pack files in data/poses/: %d\nAMM pose packs: %s", moddedState.packs,
        moddedState.ammAvailable and string.format("%d animations over all rigs", moddedState.ammClips) or "AMM not loaded"))
    if #moddedState.errors > 0 then
        ImGui.SameLine()
        style.styledText(IconGlyphs.AlertOutline, style.warnColor)
        style.tooltip(table.concat(moddedState.errors, "\n"))
    end

    if settings.posePreviewTree then
        ImGui.SameLine()
        style.drawExpandCollapseButtons("poseTree", function ()
            setOpenRecursive(state, buildTree(state), true)
            state.rows = nil
        end, function ()
            setOpenRecursive(state, buildTree(state), false)
            state.rows = nil
        end)
    end

    drawResults(record, state)
end

return posePanel
