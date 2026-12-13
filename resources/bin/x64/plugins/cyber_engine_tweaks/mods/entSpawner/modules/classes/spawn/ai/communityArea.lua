local visualized = require("modules/classes/spawn/visualized")
local style = require("modules/ui/style")
local utils = require("modules/utils/core/utils")
local history = require("modules/utils/project/history")
local registry = require("modules/utils/game/nodeRefRegistry")
local cache = require("modules/utils/game/cache")
local builder = require("modules/utils/game/entityBuilder")
local Cron = require("modules/utils/vendor/Cron")

local characterRecords = nil
local voiceTags = nil
local pendingAppearanceLoads = {}
--local HIERARCHY_ROW_BG_PERIOD = 0x991C2B3A
--local HIERARCHY_ROW_BG_PHASE = 0x991F3424
--local HIERARCHY_ROW_BG_ENTRY = 0x993B341E
local HIERARCHY_ROW_BG_PERIOD = 0x07FFFFFF
local HIERARCHY_ROW_BG_PHASE = 0x10FFFFFF
local HIERARCHY_ROW_BG_ENTRY = 0x1eFFFFFF
local HIERARCHY_ROW_TOP_PADDING = 2
local HIERARCHY_COLOR_PERIOD = 0xFF377fcd
local HIERARCHY_COLOR_PHASE = 0xFF48c731
local HIERARCHY_COLOR_ENTRY = 0xFFb7692d
---Area types of `worldCommunityRegistryItemAreaNodeType`, in enum order. `Count` is not authorable.
local AREA_TYPES = { "Regular", "Streamable", "Background" }
local AREA_TYPE_LABELS = { "Quest (Regular)", "Streamable", "Background" }
---Node class each area type is paired with. Vanilla never mixes these up.
local AREA_TYPE_NODES = {
    Regular = "worldCompiledCommunityAreaNode",
    Streamable = "worldCompiledCommunityAreaNode_Streamable",
    Background = "worldCompiledCommunityAreaNode_Streamable"
}
local DEFAULT_AREA_TYPE = "Streamable"
local AREA_TYPE_TOOLTIP = "Quest (Regular): always loaded. Entries usually start inactive until a script or quest phase activates them.\n\nStreamable: loads with its sector. Default for placed scenes.\n\nBackground: streamable ambient population that changes over time. Set a period's Quantity to 0 to empty the area."

---Initializer kinds of `communitySpawnEntry.initializers`.
local INITIALIZER_KINDS = { "voiceTag", "patrol", "squad" }
local INITIALIZER_LABELS = { voiceTag = "Voice Tag", patrol = "Patrol", squad = "Squad" }
local INITIALIZER_ICONS = { voiceTag = IconGlyphs.AccountVoice, patrol = IconGlyphs.MapMarkerPath, squad = IconGlyphs.AccountGroupOutline }
local INITIALIZER_TOOLTIPS = {
    voiceTag = "Changes the voice used by this entry's NPCs.",
    patrol = "Makes this entry's NPCs follow a Patrol Spline.",
    squad = "Groups this entry's NPCs so they fight and react together."
}
local INITIALIZER_PRESENT_TOOLTIP = "This entry already has one."
local MOVEMENT_TYPES = { "Walk", "Run", "Sprint", "Strafe", "Stand" }
local CONTINUATION_POLICIES = { "FromNextControlPoint", "FromClosestPoint", "FromBeginning" }
local DEFAULT_PATROL_ACTION = "PatrolActions.DefaultPatrolAction"
---`AIPatrolPathParameters.path` points at a worldPatrolSplineNode, so the picker only offers those.
local PATROL_SPLINE_MODULE_PATH = "meta/patrolSpline"
---`patrolAction` takes a `gamedataAIActionSmartComposite_Record`, so this lists only the composites
---that actually run something. The leaf `gamedataAIAction_Record`s of the same namespace
---(`PatrolActions.Scan`, `ScanShort`, `ScanSpot`) are nodes inside these and are not valid here,
---and `AIPatrolActionComposite` / `AIPatrolSpotActionComposite` are empty base templates.
local PATROL_ACTIONS = {
    "PatrolActions.DefaultPatrolAction",
    "PatrolActions.DroneScan",
    "PatrolActions.DroneScanShort",
    "PatrolActions.DroneScanSpot",
    "DroneArchetype.DefaultPatrolAction",
    "DroneBombusArchetype.DefaultPatrolAction",
    "DroneBombusFastArchetype.DefaultPatrolAction",
    "DroneBombusSlowArchetype.DefaultPatrolAction",
    "DroneBombusSuicideArchetype.DefaultPatrolAction",
    "DroneGriffinArchetype.DefaultPatrolAction",
    "DroneOctantArchetype.DefaultPatrolAction"
}
local PATROL_ACTION_TOOLTIP = "Action used at each patrol point.\nDefaultPatrolAction only walks the path. Scan actions make drones look around.\nChoose an action or enter a custom TweakDBID."

---`communityESquadType`, in enum order. `Unknown` is the engine's fallback and is not authorable.
local SQUAD_TYPES = { "Global", "Community", "Security" }
---Squad type determines what `value` names: `Community` takes a `FactionSquads.*` record,
---`Security` takes a security area name. Both shipped initializers carry exactly one entry.
local DEFAULT_SQUAD_TYPE = 1
local DEFAULT_SQUAD_NAME = "FactionSquads.GenericSquad"
---Every `gamedataSquad_Record` of the `FactionSquads` namespace, minus the two `_inline0` sub-records.
local FACTION_SQUADS = {
    "FactionSquads.AfterlifeMercsSquad",
    "FactionSquads.AldecadosSquad",
    "FactionSquads.AnimalsSquad",
    "FactionSquads.ArasakaSquad",
    "FactionSquads.DronesSquad",
    "FactionSquads.GenericSquad",
    "FactionSquads.KangTaoSquad",
    "FactionSquads.KurtzSquad",
    "FactionSquads.MaelstromSquad",
    "FactionSquads.MilitechSquad",
    "FactionSquads.NCPDSquad",
    "FactionSquads.ScavengersSquad",
    "FactionSquads.SecuritySquad",
    "FactionSquads.SixthStreetSquad",
    "FactionSquads.TheMoxSquad",
    "FactionSquads.TraumaTeamSquad",
    "FactionSquads.TygerClawsSquad",
    "FactionSquads.ValentinosSquad",
    "FactionSquads.VoodooBoysSquad",
    "FactionSquads.WraithsSquad"
}
local SQUAD_TYPE_TOOLTIP = "Global: shared across the world.\nCommunity: a local group using a FactionSquads record. Use for placed NPC groups.\nSecurity: uses a security area's squad."
local SQUAD_NAME_TOOLTIP = "Squad to join.\nFor Community, choose a FactionSquads record.\nFor Security, enter the security area name."

local PERIOD_HOUR_USED_TOOLTIP = "Another period in this phase already uses this hour."
local PERIOD_HOUR_DUPLICATE_TOOLTIP = "Another period uses this hour. Choose a different one."
local PERIOD_HOURS_EXHAUSTED_TOOLTIP = "This phase already uses every available time period."

---@type fun(value: any, fallback: any?): string
local sanitizeValue = utils.sanitizeText

local function ensureCharacterRecordsLoaded()
    if characterRecords ~= nil then
        return
    end

    characterRecords = {}
    local path = "data/spawnables/entity/records/records.txt"
    local file = io.open(path, "r")
    if not file then
        return
    end

    for line in file:lines() do
        local record = sanitizeValue(line)
        if record:match("^Character%.") then
            table.insert(characterRecords, record)
        end
    end

    file:close()
    table.sort(characterRecords)
end

---Voice tags collected from every shipped community initializer and character record.
local function ensureVoiceTagsLoaded()
    if voiceTags ~= nil then
        return
    end

    voiceTags = {}
    local file = io.open("data/static/community_voice_tags.txt", "r")
    if not file then
        return
    end

    for line in file:lines() do
        local tag = sanitizeValue(line)
        if tag ~= "" then
            table.insert(voiceTags, tag)
        end
    end

    file:close()
    table.sort(voiceTags)
end

---@param kind string
---@return table
local function createInitializer(kind)
    if kind == "patrol" then
        -- Defaults are the dominant shipped values, which are also the engine defaults of
        -- AIPatrolPathParameters. `patrolWithWeapon` is the one near even split (265 / 199).
        return {
            type = "patrol",
            path = "",
            movementType = 0,
            continuationPolicy = 0,
            startFromClosestPoint = true,
            patrolWithWeapon = false,
            isBackAndForth = true,
            isInfinite = true,
            numberOfLoops = 1,
            sortPatrolPoints = true,
            patrolAction = DEFAULT_PATROL_ACTION
        }
    end

    if kind == "squad" then
        return { type = "squad", squadType = DEFAULT_SQUAD_TYPE, squadName = DEFAULT_SQUAD_NAME }
    end

    return { type = "voiceTag", voiceTagName = "" }
end

---@param initializer table
---@return table
local function normalizeInitializer(initializer)
    if type(initializer) ~= "table" then
        return createInitializer("voiceTag")
    end

    if initializer.type == "squad" then
        initializer.squadType = math.min(#SQUAD_TYPES - 1, math.max(0, math.floor(tonumber(initializer.squadType) or DEFAULT_SQUAD_TYPE)))
        initializer.squadName = sanitizeValue(initializer.squadName)
        return initializer
    end

    if initializer.type ~= "patrol" then
        initializer.type = "voiceTag"
        initializer.voiceTagName = sanitizeValue(initializer.voiceTagName)
        return initializer
    end

    initializer.path = sanitizeValue(initializer.path)
    initializer.movementType = math.floor(tonumber(initializer.movementType) or 0)
    initializer.continuationPolicy = math.floor(tonumber(initializer.continuationPolicy) or 0)
    initializer.startFromClosestPoint = initializer.startFromClosestPoint ~= false
    initializer.patrolWithWeapon = initializer.patrolWithWeapon == true
    initializer.isBackAndForth = initializer.isBackAndForth ~= false
    initializer.isInfinite = initializer.isInfinite ~= false
    initializer.numberOfLoops = math.max(1, math.floor(tonumber(initializer.numberOfLoops) or 1))
    initializer.sortPatrolPoints = initializer.sortPatrolPoints ~= false
    initializer.patrolAction = sanitizeValue(initializer.patrolAction, DEFAULT_PATROL_ACTION)

    return initializer
end

local function copyList(values)
    local list = {}
    for _, value in ipairs(values or {}) do
        table.insert(list, value)
    end

    return list
end

local function buildSelectorOptions(baseOptions, currentValue)
    local options = copyList(baseOptions)
    local current = sanitizeValue(currentValue)

    if current ~= "" and utils.indexValue(options, current) == -1 then
        table.insert(options, 1, current)
    end

    return options
end

local function normalizeAppearanceOptions(appearances)
    local options = {}
    local dedupe = {}

    for _, appearance in ipairs(appearances or {}) do
        local name = sanitizeValue(appearance)
        if name ~= "" and not dedupe[name] then
            dedupe[name] = true
            table.insert(options, name)
        end
    end

    table.sort(options)
    if #options == 0 then
        table.insert(options, "default")
    end

    return options
end

---Default appearance of an asset: the first option naming "default", else the first option.
---@param options string[]
---@return string
local function getPreferredAppearanceOption(options)
    for _, option in ipairs(options or {}) do
        local cleanOption = sanitizeValue(option)
        if cleanOption ~= "" and string.find(string.lower(cleanOption), "default", 1, true) then
            return cleanOption
        end
    end

    local firstOption = sanitizeValue(options and options[1] or "")
    if firstOption ~= "" then
        return firstOption
    end

    return "default"
end

---Collect the hours used by the time periods of a phase.
---@param periods table
---@param ignoreKey any? Key of the period to exclude, e.g. the one currently being drawn.
---@return table<number, boolean> usedHours
local function collectUsedPeriodHours(periods, ignoreKey)
    local usedHours = {}

    for key, period in pairs(periods or {}) do
        if key ~= ignoreKey then
            usedHours[math.floor(tonumber(period and period.hour) or 0)] = true
        end
    end

    return usedHours
end

---Get the first hour not yet used by any time period of a phase.
---@param periods table
---@param hourCount number Number of selectable hours.
---@return number? hour Nil if every hour is already used.
local function getFirstUnusedPeriodHour(periods, hourCount)
    local usedHours = collectUsedPeriodHours(periods)

    for hour = 0, hourCount - 1 do
        if not usedHours[hour] then
            return hour
        end
    end

    return nil
end

---Collect the names used by the siblings of an item, so a new name can be checked against them.
---@param items table Array of entries or phases.
---@param field string Name field, `entryName` or `phaseName`.
---@param ignoreKey any? Key of the item the name is for, e.g. the one being renamed.
---@return table<string, boolean> usedNames
local function collectUsedNames(items, field, ignoreKey)
    local usedNames = {}

    for key, item in pairs(items or {}) do
        if key ~= ignoreKey then
            local name = sanitizeValue(item and item[field] or "")
            if name ~= "" then
                usedNames[name] = true
            end
        end
    end

    return usedNames
end

---Increment `name` until no sibling uses it, like the spawned hierarchy does for groups and assets.
---Empty names are left as they are, they show up as a placeholder in the UI.
---@param items table Array of entries or phases.
---@param field string Name field, `entryName` or `phaseName`.
---@param name string Wanted name.
---@param ignoreKey any? Key of the item the name is for, e.g. the one being renamed.
---@return string uniqueName
local function getUniqueName(items, field, name, ignoreKey)
    local unique = sanitizeValue(name)
    if unique == "" then
        return unique
    end

    local usedNames = collectUsedNames(items, field, ignoreKey)
    while usedNames[unique] do
        unique = utils.generateCopyName(unique)
    end

    return unique
end

local function collectPhaseNames(phases)
    local names = {}
    local dedupe = {}
    local firstName = nil

    for _, phase in ipairs(phases or {}) do
        local name = sanitizeValue(phase and phase.phaseName or "")
        if name ~= "" then
            if firstName == nil then
                firstName = name
            end

            if not dedupe[name] then
                dedupe[name] = true
                table.insert(names, name)
            end
        end
    end

    return names, firstName
end

local function buildInitialPhaseOptions(phases)
    local phaseNames, firstName = collectPhaseNames(phases)
    local options = {}
    local fallback = "default"

    if #phaseNames == 0 then
        table.insert(options, "default")
    else
        for _, name in ipairs(phaseNames) do
            table.insert(options, name)
        end
        fallback = firstName or "default"
    end

    return options, fallback, phaseNames
end

local function getRecordDisplayName(recordID)
    local cleanRecord = sanitizeValue(recordID)
    if cleanRecord == "" then
        return "None"
    end

    local shortName = cleanRecord:match("([^%.]+)$")
    return shortName ~= nil and shortName ~= "" and shortName or cleanRecord
end

local function requestCharacterAppearances(recordID)
    local record = sanitizeValue(recordID)
    if record == "" or not record:match("^Character%.") then
        return { "default" }, true
    end

    local cacheKey = record .. "_apps"
    local cached = cache.getValue(cacheKey)
    if type(cached) == "table" then
        return normalizeAppearanceOptions(cached), true
    end

    if pendingAppearanceLoads[cacheKey] ~= true then
        pendingAppearanceLoads[cacheKey] = true

        local finished = false
        local function complete(apps)
            if finished then
                return
            end

            finished = true
            pendingAppearanceLoads[cacheKey] = nil
            cache.addValue(cacheKey, apps or {})
        end

        local templateFlat = TweakDB:GetFlat(record .. ".entityTemplatePath")
        local templateHash = templateFlat and templateFlat.hash
        if not templateHash then
            complete({})
            return { "default" }, false
        end

        local templateResRef = ResRef.FromHash(templateHash)
        local depot = Game.GetResourceDepot()
        local exists = false
        if depot then
            pcall(function()
                exists = depot:ResourceExists(templateResRef)
            end)
        end
        if not exists then
            complete({})
            return { "default" }, false
        end

        Cron.After(2.5, function()
            complete({})
        end)

        local ok = pcall(function()
            builder.registerLoadResource(templateResRef, function(resource)
                local apps = {}
                if resource and resource.appearances then
                    for _, appearance in ipairs(resource.appearances) do
                        if appearance and appearance.name and appearance.name.value then
                            table.insert(apps, appearance.name.value)
                        end
                    end
                end

                complete(apps)
            end)
        end)
        if not ok then
            complete({})
        end
    end

    return { "default" }, false
end

---Resolve a stored area type to a supported one.
---@param areaType any
---@return string
local function resolveAreaType(areaType)
    return AREA_TYPE_NODES[areaType] ~= nil and areaType or DEFAULT_AREA_TYPE
end

---Class for worldCompiledCommunityAreaNode / worldCompiledCommunityAreaNode_Streamable
---@class community : visualized
---@field areaType string
---@field entries table
---@field periodEnums table
---@field periodLinkMode table<string, string>
---@field hierarchyOpen table<string, boolean>
---@field hierarchyBaseCursorX number?
---@field entryInitialPhaseSearch table<string, string>
---@field entryInitialPhaseTouched table<string, boolean>
---@field phaseAppearanceSelector table<string, {search: string, custom: string, customNames: table<string, boolean>}> Appearance selector state per phase, keyed `entry|phase`.
local community = setmetatable({}, { __index = visualized })

function community:new()
	local o = visualized.new(self)

    o.spawnListType = "files"
    o.dataType = "Community"
    o.spawnDataPath = "data/spawnables/ai/community/"
    o.modulePath = "ai/communityArea"
    -- Decided by `areaType`, kept in sync by loadSpawnData and the Area Type selector.
    o.node = AREA_TYPE_NODES[DEFAULT_AREA_TYPE]
    o.description = "A collection of NPCs, with their phases, time periods and assigned spots."
    o.icon = IconGlyphs.AccountGroup

    o.previewed = true
    o.previewColor = "palegreen"

    o.primaryRange = 250
    o.streamingMultiplier = 5

    o.areaType = DEFAULT_AREA_TYPE

    o.entries = {}
    o.entryRecordSearch = {}
    o.phaseAppearanceSelector = {}
    o.initializerVoiceSearch = {}
    o.initializerActionSearch = {}
    o.initializerSquadSearch = {}
    o.periodLinkMode = {}
    o.hierarchyOpen = {}
    o.hierarchyBaseCursorX = nil
    o.entryInitialPhaseSearch = {}
    o.entryInitialPhaseTouched = {}
    o.periodEnums = {
        "Morning",
        "Day",
        "Evening",
        "Night",
        "Midnight",
        "1:00 AM",
        "2:00 AM",
        "3:00 AM",
        "4:00 AM",
        "5:00 AM",
        "6:00 AM",
        "7:00 AM",
        "8:00 AM",
        "9:00 AM",
        "10:00 AM",
        "11:00 AM",
        "Noon",
        "1:00 PM",
        "2:00 PM",
        "3:00 PM",
        "4:00 PM",
        "5:00 PM",
        "6:00 PM",
        "7:00 PM",
        "8:00 PM",
        "9:00 PM",
        "10:00 PM",
        "11:00 PM"
    }

    setmetatable(o, { __index = self })
   	return o
end

function community:loadSpawnData(data, position, rotation)
    visualized.loadSpawnData(self, data, position, rotation)

    -- The payload is shared with long lived tables (spawn list entry, clipboard, project cache),
    -- so the nested entry tree must not be aliased into this spawnable.
    self.entries = utils.deepcopy(self.entries or {})
    self.areaType = resolveAreaType(self.areaType)
    -- `node` is a class identity key and never restored from the payload, so it is derived here.
    self.node = self:getNodeType()
end

---Node class this community exports as, decided by its area type.
---@return string
function community:getNodeType()
    return AREA_TYPE_NODES[self.areaType] or AREA_TYPE_NODES[DEFAULT_AREA_TYPE]
end

---@return string
function community:getAreaType()
    return resolveAreaType(self.areaType)
end

---Whether the area node belongs in the project's always loaded sector instead of its own one.
---@return boolean
function community:isAlwaysLoadedHosted()
    return self:getAreaType() == "Regular"
end

---Default `entryActiveOnStart` for a new entry. Quest communities are switched on by a script or
---questphase, the other two carry ambient NPCs that are there from the start.
---@return boolean
function community:getDefaultEntryActiveOnStart()
    return not self:isAlwaysLoadedHosted()
end

---Default `alwaysSpawned` for a new phase. Only quest communities use it in shipped data.
---@return boolean
function community:getDefaultAlwaysSpawned()
    return self:isAlwaysLoadedHosted()
end

function community:save()
    local data = visualized.save(self)

    data.areaType = self:getAreaType()
    data.entries = utils.deepcopy(self.entries)

    return data
end

local function drawSectionHeader(title, count)
    local label = string.format("%s (%d)", title, count)
    local screenX, screenY = ImGui.GetCursorScreenPos()
    local drawList = ImGui.GetWindowDrawList()
    local fontSize = ImGui.GetFontSize()
    local offset = 0.2 * (style.viewSize or 1)

    ImGui.Text(label)

    if drawList then
        ImGui.ImDrawListAddText(drawList, fontSize, screenX + offset, screenY, style.regularColor, label)
        ImGui.ImDrawListAddText(drawList, fontSize, screenX, screenY + offset, style.regularColor, label)
    end

    ImGui.PopStyleColor()
end

local function drawIconActionButton(icon, id, tooltipText)
    style.pushButtonNoBG(true)
    local clicked = ImGui.Button(icon .. "##" .. id)
    style.pushButtonNoBG(false)
    if tooltipText and tooltipText ~= "" then
        style.tooltip(tooltipText)
    end

    return clicked
end

local function getHierarchyTypeColor(level)
    if level == "entry" then
        return HIERARCHY_COLOR_ENTRY
    elseif level == "phase" then
        return HIERARCHY_COLOR_PHASE
    end

    return HIERARCHY_COLOR_PERIOD
end

local function drawHierarchyDisclosureButton(id, isOpen, level)
    style.pushButtonNoBG(true)
    ImGui.PushStyleVar(ImGuiStyleVar.FramePadding, 0, 0)
    ImGui.PushStyleColor(ImGuiCol.Text, getHierarchyTypeColor(level))
    local clicked = ImGui.Button((isOpen and IconGlyphs.MenuDownOutline or IconGlyphs.MenuRightOutline) .. "##" .. id)
    ImGui.PopStyleColor()
    ImGui.PopStyleVar()
    style.pushButtonNoBG(false)
    return clicked
end

local function hierarchyIndent()
    return 17 * style.viewSize
end

---@class DuplicateDeleteOpts
---@field duplicateDisabled boolean? Greys out the duplicate button.
---@field duplicateTooltip string? Replacement tooltip for the duplicate button.
---@param duplicateId string
---@param deleteId string
---@param opts DuplicateDeleteOpts?
---@return boolean duplicateClicked
---@return boolean deleteClicked
local function drawDuplicateDeleteButtons(duplicateId, deleteId, opts)
    opts = opts or {}
    local duplicateClicked = false
    local deleteClicked = false

    ImGui.SameLine()
    local currentX = ImGui.GetCursorPosX()
    local availableWidth = tonumber((ImGui.GetContentRegionAvail())) or 0
    local duplicateTextWidth, _ = ImGui.CalcTextSize(IconGlyphs.ContentDuplicate)
    local deleteTextWidth, _ = ImGui.CalcTextSize(IconGlyphs.DeleteOutline)
    local framePaddingX = ImGui.GetStyle().FramePadding.x
    local buttonsWidth = duplicateTextWidth + deleteTextWidth + 4 * framePaddingX + ImGui.GetStyle().ItemSpacing.x
    local rightAlignedX = currentX + math.max(0, availableWidth - buttonsWidth)
    if rightAlignedX > currentX then
        ImGui.SetCursorPosX(rightAlignedX)
    end

    ImGui.BeginDisabled(opts.duplicateDisabled == true)
    duplicateClicked = drawIconActionButton(IconGlyphs.ContentDuplicate, duplicateId, nil)
    ImGui.EndDisabled()
    style.tooltip(opts.duplicateTooltip or "Duplicate", ImGuiHoveredFlags.AllowWhenDisabled)
    ImGui.SameLine()
    deleteClicked = style.dangerButton(IconGlyphs.DeleteOutline .. "##" .. deleteId)
    style.tooltip("Delete")

    return duplicateClicked, deleteClicked
end

---@class ContextOpts
---@field duplicateDisabled boolean? Greys out the duplicate entry.
---@field prepareDuplicate fun(copy: table)? Called on the copy before it gets inserted.
---@param key any
---@param tbl table
---@param opts ContextOpts?
function community:drawContext(key, tbl, opts)
    opts = opts or {}

    if ImGui.BeginPopupContextItem("##remove" .. key, ImGuiPopupFlags.MouseButtonRight) then
        if ImGui.MenuItem(IconGlyphs.DeleteOutline .. " Delete") then
            history.addAction(history.getElementChange(self.object))
            table.remove(tbl, key)
        end
        ImGui.BeginDisabled(opts.duplicateDisabled == true)
        if ImGui.MenuItem(IconGlyphs.ContentDuplicate .. " Duplicate") then
            history.addAction(history.getElementChange(self.object))
            local copy = utils.deepcopy(tbl[key])
            if opts.prepareDuplicate then
                opts.prepareDuplicate(copy)
            end
            table.insert(tbl, copy)
        end
        ImGui.EndDisabled()
        ImGui.EndPopup()
    end
end

function community:getHierarchyState(key, defaultOpen)
    local state = self.hierarchyOpen[key]
    if state == nil then
        state = defaultOpen ~= false
        self.hierarchyOpen[key] = state
    end

    return state
end

---@param isOpen boolean
function community:setHierarchyStateForAll(isOpen)
    for _, entry in ipairs(self.entries or {}) do
        local entryHierarchyKey = "entry:" .. tostring(entry)
        self.hierarchyOpen[entryHierarchyKey] = isOpen

        for _, phase in ipairs(entry.phases or {}) do
            local phaseHierarchyKey = entryHierarchyKey .. "/phase:" .. tostring(phase)
            self.hierarchyOpen[phaseHierarchyKey] = isOpen

            for _, period in ipairs(phase.timePeriods or {}) do
                local periodHierarchyKey = phaseHierarchyKey .. "/period:" .. tostring(period)
                self.hierarchyOpen[periodHierarchyKey] = isOpen
            end
        end
    end
end

---@param level string?
function community:drawHierarchyRowBackground(level)
    local topPadding = HIERARCHY_ROW_TOP_PADDING * style.viewSize
    local cursorX = ImGui.GetCursorPosX()
    local baseX = self.hierarchyBaseCursorX or cursorX
    local rowX, rowY = ImGui.GetCursorScreenPos()
    local xOffset = math.max(0, cursorX - baseX)
    local rowWidth = tonumber((ImGui.GetContentRegionAvail())) or 0
    rowWidth = rowWidth + xOffset
    if rowWidth <= 0 then
        return
    end

    local drawList = ImGui.GetWindowDrawList()
    local color
    if level == "entry" then
        color = HIERARCHY_ROW_BG_ENTRY
    elseif level == "phase" then
        color = HIERARCHY_ROW_BG_PHASE
    else
        color = HIERARCHY_ROW_BG_PERIOD
    end

    local rowHeight = topPadding + ImGui.GetFrameHeight() + 2 * style.viewSize
    ImGui.ImDrawListAddRectFilled(drawList, rowX, rowY, rowX - xOffset + rowWidth, rowY + rowHeight, color, 4 * style.viewSize)

    if topPadding > 0 then
        ImGui.SetCursorPosY(ImGui.GetCursorPosY() + topPadding)
    end
end

function community:drawPhaseAppearances(entryKey, phaseKey, entry, phase)
    phase.appearances = phase.appearances or {}

    local baseAppearanceOptions, loaded = requestCharacterAppearances(entry.characterRecordId)
    local appearancesHeader = style.resolveActionLabelNoIconOnly(IconGlyphs.Hanger, "Appearances", nil)
    drawSectionHeader(appearancesHeader, #phase.appearances)

    local stateKey = string.format("%s|%s", tostring(entryKey), tostring(phaseKey))
    local state = self.phaseAppearanceSelector[stateKey]
    if not state then
        state = { search = "", custom = "", customNames = {} }
        self.phaseAppearanceSelector[stateKey] = state
    end

    local listed = {}
    for _, option in ipairs(baseAppearanceOptions) do
        listed[option] = true
    end

    -- Once the asset's appearances are known, an empty name or a "default" the asset does not list
    -- stands for its default appearance, as in the AI spot preview.
    if loaded then
        local preferredAppearance = getPreferredAppearanceOption(baseAppearanceOptions)
        for appKey, appearance in ipairs(phase.appearances) do
            local name = sanitizeValue(appearance)
            if not listed[name] and (name == "" or string.lower(name) == "default") then
                phase.appearances[appKey] = preferredAppearance
            end
        end
    end

    -- The list holds one name per draw option, so the count of a name is how often it is listed.
    local counts = {}
    local order = {}
    for _, appearance in ipairs(phase.appearances) do
        local name = sanitizeValue(appearance)
        if name ~= "" then
            if counts[name] == nil then
                counts[name] = 0
                table.insert(order, name)
            end
            counts[name] = counts[name] + 1
        end
    end

    -- Unlisted names stay in the selector at 0, so lowering one to 0 does not make it vanish.
    for name, _ in pairs(counts) do
        if not listed[name] then
            state.customNames[name] = true
        end
    end
    for name, _ in pairs(state.customNames) do
        if not listed[name] and counts[name] == nil then
            counts[name] = 0
        end
    end

    local previewParts = {}
    local tooltipLines = {}
    for _, name in ipairs(order) do
        table.insert(previewParts, counts[name] > 1 and string.format("%s ×%d", name, counts[name]) or name)
        table.insert(tooltipLines, string.format("%s ×%d", name, counts[name]))
    end
    table.insert(tooltipLines, "")
    table.insert(tooltipLines, loaded
        and "Set how many times each appearance is listed. Listing one several times makes it come up more often."
        or "Appearances are loading. Use 'default' or add a custom one.")

    ImGui.Indent(hierarchyIndent())
    local changed
    changed, state.search, state.custom = style.drawSearchableCountCombo({
        comboId = "##appearances",
        previewLabel = #previewParts > 0 and table.concat(previewParts, ", ") or "None",
        tooltip = table.concat(tooltipLines, "\n"),
        comboWidth = style.getMaxWidth(220) * style.viewSize,
        options = baseAppearanceOptions,
        counts = counts,
        element = self.object,
        countTooltip = "How many times this appearance is listed",
        searchValue = state.search,
        searchHint = "Search appearance...",
        customValue = state.custom,
        customHint = "Custom appearance...",
        customTooltip = "Add this appearance, or one more of it"
    })
    ImGui.Unindent(hierarchyIndent())

    if not changed then
        return
    end

    -- Names keep the order of their first occurrence, new ones go last.
    local added = {}
    for name, count in pairs(counts) do
        if count > 0 and utils.indexValue(order, name) == -1 then
            table.insert(added, name)
        end
    end
    table.sort(added)
    for _, name in ipairs(added) do
        table.insert(order, name)
    end

    local appearances = {}
    for _, name in ipairs(order) do
        for _ = 1, counts[name] do
            table.insert(appearances, name)
        end
    end
    phase.appearances = appearances
end

---@param entryKey any
---@param key any
---@param initializer table
---@return boolean deleteRequested
function community:drawVoiceTagInitializer(entryKey, key, initializer)
    ensureVoiceTagsLoaded()

    style.mutedText(INITIALIZER_ICONS.voiceTag)
    style.tooltip(INITIALIZER_TOOLTIPS.voiceTag)
    ImGui.SameLine()

    local searchKey = string.format("%s|%s", tostring(entryKey), tostring(key))
    local search = self.initializerVoiceSearch[searchKey] or ""
    local options = buildSelectorOptions(voiceTags, initializer.voiceTagName)
    initializer.voiceTagName, search, _ = style.trackedSearchDropdown(
        "##voiceTagName",
        "Search voice tag...",
        initializer.voiceTagName,
        search,
        options,
        {
            element = self.object,
            width = math.max(140, style.getMaxWidth(260) - 40),
            matchContentWidth = true,
            allowCustom = true,
            tooltip = "Voice used by this entry's NPCs. Choose a tag or enter a custom one."
        }
    )
    self.initializerVoiceSearch[searchKey] = search

    ImGui.SameLine()
    local deleteRequested = style.dangerButton(IconGlyphs.DeleteOutline .. "##deleteInitializer")
    style.tooltip("Delete")

    return deleteRequested
end

---@param entryKey any
---@param key any
---@param initializer table
---@return boolean deleteRequested
function community:drawPatrolInitializer(entryKey, key, initializer)
    style.mutedText(INITIALIZER_ICONS.patrol)
    style.tooltip(INITIALIZER_TOOLTIPS.patrol)
    ImGui.SameLine()

    initializer.path, _ = registry.drawNodeRefSelector(math.max(120, style.getMaxWidth(260) - 80), initializer.path, self.object, true, {
        id = "##patrolPath",
        modulePath = PATROL_SPLINE_MODULE_PATH,
        hint = "$/#patrol_spline",
        listHeight = 140,
        emptyListText = "No Patrol Spline with a NodeRef in this project.",
        tooltip = "Path the NPCs patrol. Only splines with a NodeRef are listed."
    })
    ImGui.SameLine()

    if drawIconActionButton(IconGlyphs.CogOutline, "patrolSettings", nil) then
        ImGui.OpenPopup("##patrolSettingsPopup")
    end
    style.tooltip(string.format(
        "Movement Type: %s\nPatrol Action: %s\nWith Weapon: %s\nBack And Forth: %s\nInfinite: %s",
        MOVEMENT_TYPES[initializer.movementType + 1] or MOVEMENT_TYPES[1],
        initializer.patrolAction ~= "" and initializer.patrolAction or DEFAULT_PATROL_ACTION,
        initializer.patrolWithWeapon and "true" or "false",
        initializer.isBackAndForth and "true" or "false",
        initializer.isInfinite and "true" or "false"
    ))

    style.constrainPopupToViewport("##patrolSettingsPopup")
    if ImGui.BeginPopup("##patrolSettingsPopup") then
        local labels = {
            "Movement Type", "Continuation Policy", "Patrol Action", "Start From Closest Point",
            "Patrol With Weapon", "Back And Forth", "Infinite", "Number Of Loops", "Sort Patrol Points"
        }
        local controlX = ImGui.GetCursorPosX() + utils.getTextMaxWidth(labels) + 2 * ImGui.GetStyle().ItemSpacing.x
        local function drawLabel(label)
            ImGui.AlignTextToFramePadding()
            style.mutedText(label)
            ImGui.SameLine()
            ImGui.SetCursorPosX(controlX)
        end

        drawLabel("Movement Type")
        initializer.movementType, _ = style.trackedCombo(self.object, "##movementType", initializer.movementType, MOVEMENT_TYPES, 160, {
            tooltip = "NPC movement speed along the path."
        })

        drawLabel("Continuation Policy")
        initializer.continuationPolicy, _ = style.trackedCombo(self.object, "##continuationPolicy", initializer.continuationPolicy, CONTINUATION_POLICIES, 160, {
            tooltip = "Where NPCs resume after an interruption."
        })

        drawLabel("Patrol Action")
        local actionSearchKey = string.format("%s|%s", tostring(entryKey), tostring(key))
        local actionSearch = self.initializerActionSearch[actionSearchKey] or ""
        initializer.patrolAction, actionSearch, _ = style.trackedSearchDropdown(
            "##patrolAction",
            "Search patrol action...",
            initializer.patrolAction,
            actionSearch,
            buildSelectorOptions(PATROL_ACTIONS, initializer.patrolAction),
            {
                element = self.object,
                width = 260,
                matchContentWidth = true,
                allowCustom = true,
                tooltip = PATROL_ACTION_TOOLTIP
            }
        )
        self.initializerActionSearch[actionSearchKey] = actionSearch

        drawLabel("Start From Closest Point")
        style.tooltip("Joins the path at the nearest point instead of its start.")
        initializer.startFromClosestPoint, _ = style.trackedCheckbox(self.object, "##startFromClosestPoint", initializer.startFromClosestPoint)

        drawLabel("Patrol With Weapon")
        style.tooltip("NPCs patrol with their weapons drawn.")
        initializer.patrolWithWeapon, _ = style.trackedCheckbox(self.object, "##patrolWithWeapon", initializer.patrolWithWeapon)

        drawLabel("Back And Forth")
        style.tooltip("NPCs retrace the path instead of looping to its start.")
        initializer.isBackAndForth, _ = style.trackedCheckbox(self.object, "##isBackAndForth", initializer.isBackAndForth)

        drawLabel("Infinite")
        style.tooltip("NPCs patrol for as long as they are spawned.")
        initializer.isInfinite, _ = style.trackedCheckbox(self.object, "##isInfinite", initializer.isInfinite)

        drawLabel("Number Of Loops")
        ImGui.BeginDisabled(initializer.isInfinite)
        local loopsChanged
        initializer.numberOfLoops, loopsChanged = style.trackedIntInput(self.object, "##numberOfLoops", initializer.numberOfLoops, 1, 9999999, 85, 1, 10)
        if loopsChanged then
            initializer.numberOfLoops = math.floor(initializer.numberOfLoops)
        end
        ImGui.EndDisabled()
        style.tooltip("Number of patrol loops. Ignored when Infinite is on.", ImGuiHoveredFlags.AllowWhenDisabled)

        drawLabel("Sort Patrol Points")
        style.tooltip("Uses the spline's point order instead of the authored order.")
        initializer.sortPatrolPoints, _ = style.trackedCheckbox(self.object, "##sortPatrolPoints", initializer.sortPatrolPoints)

        ImGui.EndPopup()
    end

    ImGui.SameLine()
    local deleteRequested = style.dangerButton(IconGlyphs.DeleteOutline .. "##deleteInitializer")
    style.tooltip("Delete")

    return deleteRequested
end

---@param entryKey any
---@param key any
---@param initializer table
---@return boolean deleteRequested
function community:drawSquadInitializer(entryKey, key, initializer)
    style.mutedText(INITIALIZER_ICONS.squad)
    style.tooltip(INITIALIZER_TOOLTIPS.squad)
    ImGui.SameLine()

    initializer.squadType, _ = style.trackedCombo(self.object, "##squadType", initializer.squadType, SQUAD_TYPES, 110, {
        tooltip = SQUAD_TYPE_TOOLTIP
    })
    ImGui.SameLine()

    local searchKey = string.format("%s|%s", tostring(entryKey), tostring(key))
    local search = self.initializerSquadSearch[searchKey] or ""
    initializer.squadName, search, _ = style.trackedSearchDropdown(
        "##squadName",
        "Search squad...",
        initializer.squadName,
        search,
        buildSelectorOptions(FACTION_SQUADS, initializer.squadName),
        {
            element = self.object,
            width = math.max(140, style.getMaxWidth(260) - 150),
            matchContentWidth = true,
            allowCustom = true,
            tooltip = SQUAD_NAME_TOOLTIP
        }
    )
    self.initializerSquadSearch[searchKey] = search

    ImGui.SameLine()
    local deleteRequested = style.dangerButton(IconGlyphs.DeleteOutline .. "##deleteInitializer")
    style.tooltip("Delete")

    return deleteRequested
end

---@param entryKey any
---@param entry table
function community:drawEntryInitializers(entryKey, entry)
    entry.initializers = entry.initializers or {}

    -- Normalized up front, the add menu needs every kind before the first row is drawn.
    local present = {}
    for key, initializer in ipairs(entry.initializers) do
        entry.initializers[key] = normalizeInitializer(initializer)
        present[entry.initializers[key].type] = true
    end

    local header = style.resolveActionLabelNoIconOnly(IconGlyphs.Tune, "Initializers", nil)
    drawSectionHeader(header, #entry.initializers)
    ImGui.SameLine()
    if ImGui.Button("+##addInitializer") then
        ImGui.OpenPopup("##addInitializerPopup")
    end
    style.tooltip("Override a character property for this entry.")

    style.constrainPopupToViewport("##addInitializerPopup")
    if ImGui.BeginPopup("##addInitializerPopup") then
        for _, kind in ipairs(INITIALIZER_KINDS) do
            local exists = present[kind] == true
            ImGui.BeginDisabled(exists)
            if ImGui.MenuItem(INITIALIZER_ICONS[kind] .. " " .. INITIALIZER_LABELS[kind]) then
                history.addAction(history.getElementChange(self.object))
                table.insert(entry.initializers, createInitializer(kind))
            end
            ImGui.EndDisabled()
            style.tooltip(exists and INITIALIZER_PRESENT_TOOLTIP or INITIALIZER_TOOLTIPS[kind], ImGuiHoveredFlags.AllowWhenDisabled)
        end
        ImGui.EndPopup()
    end

    ImGui.Indent(hierarchyIndent())
    for key, _ in pairs(entry.initializers) do
        ImGui.PushID(key)

        local initializer = entry.initializers[key]

        local deleteRequested
        if initializer.type == "patrol" then
            deleteRequested = self:drawPatrolInitializer(entryKey, key, initializer)
        elseif initializer.type == "squad" then
            deleteRequested = self:drawSquadInitializer(entryKey, key, initializer)
        else
            deleteRequested = self:drawVoiceTagInitializer(entryKey, key, initializer)
        end

        ImGui.PopID()

        if deleteRequested then
            history.addAction(history.getElementChange(self.object))
            table.remove(entry.initializers, key)
            local searchKey = string.format("%s|%s", tostring(entryKey), tostring(key))
            self.initializerVoiceSearch[searchKey] = nil
            self.initializerActionSearch[searchKey] = nil
            self.initializerSquadSearch[searchKey] = nil
            break
        end
    end
    ImGui.Unindent(hierarchyIndent())
end

function community:drawSpotNodeRefs(period)
    period.spotNodeRefs = period.spotNodeRefs or {}

    for key, _ in pairs(period.spotNodeRefs) do
        ImGui.PushID(key)

        if period.isSequence then
            style.mutedText(string.format("%d.", key))
        else
            style.mutedText(IconGlyphs.CircleSmall)
        end
        ImGui.SameLine()

        period.spotNodeRefs[key], _ = registry.drawNodeRefSelector(math.max(120, style.getMaxWidth(220) - 30), period.spotNodeRefs[key], self.object, true)
        ImGui.SameLine()
        if style.dangerButton(IconGlyphs.DeleteOutline .. "##deleteSpotNodeRef") then
            history.addAction(history.getElementChange(self.object))
            table.remove(period.spotNodeRefs, key)
        end
        style.tooltip("Delete")

        ImGui.PopID()
    end

    if ImGui.Button("+ [Spot Ref]") then
        history.addAction(history.getElementChange(self.object))
        period.markings = {}
        table.insert(period.spotNodeRefs, "")
    end
end

function community:drawMarkings(period)
    period.markings = period.markings or {}

    for key, _ in pairs(period.markings) do
        ImGui.PushID(key)

        period.markings[key], _ = style.trackedTextField(self.object, "##marking", period.markings[key], "", style.getMaxWidth(220) - 30)
        ImGui.SameLine()
        if style.dangerButton(IconGlyphs.DeleteOutline .. "##deleteMarking") then
            history.addAction(history.getElementChange(self.object))
            table.remove(period.markings, key)
        end
        style.tooltip("Delete")

        ImGui.PopID()
    end

    if ImGui.Button("+ [Marking]") then
        history.addAction(history.getElementChange(self.object))
        period.spotNodeRefs = {}
        table.insert(period.markings, "")
    end
end

function community:drawPeriod(periods, periodKey, periodHierarchyKey)
    local period = periods[periodKey]
    if not period then
        return false
    end

    period.hour = math.floor(tonumber(period.hour) or 1)
    period.isSequence = period.isSequence == true
    period.quantity = math.floor(tonumber(period.quantity) or 1)
    period.markings = period.markings or {}
    period.spotNodeRefs = period.spotNodeRefs or {}
    local periodLabel = self.periodEnums[period.hour + 1] or tostring(period.hour)
    self:drawHierarchyRowBackground("period")

    local usedHours = collectUsedPeriodHours(periods, periodKey)
    local isDuplicateHour = usedHours[period.hour] == true
    local nextFreeHour = getFirstUnusedPeriodHour(periods, #self.periodEnums)
    local usedHourOptions = {}
    for hour in pairs(usedHours) do
        usedHourOptions[hour + 1] = true
    end

    local periodOpen = self:getHierarchyState(periodHierarchyKey, false)
    if drawHierarchyDisclosureButton("periodHierarchy", periodOpen, "period") then
        periodOpen = not periodOpen
        self.hierarchyOpen[periodHierarchyKey] = periodOpen
    end
    self:drawContext(periodKey, periods, {
        duplicateDisabled = nextFreeHour == nil,
        prepareDuplicate = function(copy)
            copy.hour = nextFreeHour
        end
    })


    local modeKey = tostring(period)
    local linkMode = self.periodLinkMode[modeKey]
    if linkMode ~= "marking" and linkMode ~= "nodeRef" then
        linkMode = (#period.markings > 0 and #period.spotNodeRefs == 0) and "marking" or "nodeRef"
    end

    ImGui.SameLine()
    if periodOpen then
        style.drawIconLabelRow(nil, string.format("[%d]", periodKey))
        ImGui.SameLine()
        period.hour, _ = style.trackedCombo(self.object, "##hour", period.hour, self.periodEnums, 150, {
            tooltip = "Named hour mappings:\nMidnight = 0:00\nMorning = 6:00\nDay = 9:00\nEvening = 18:00\nNight = 22:00",
            disabledOptions = usedHourOptions,
            disabledTooltip = PERIOD_HOUR_USED_TOOLTIP
        })
        if isDuplicateHour then
            ImGui.SameLine()
            style.styledText(IconGlyphs.AlertOutline, style.warnColor)
            style.tooltip(PERIOD_HOUR_DUPLICATE_TOOLTIP)
        end

        ImGui.SameLine()
        local nextSequence, sequenceChanged = style.toggleButton(IconGlyphs.Numeric .. "##isSequence", period.isSequence)
        if sequenceChanged then
            history.addAction(history.getElementChange(self.object))
            period.isSequence = nextSequence
        end
        style.tooltip("Sequence: " .. tostring(period.isSequence) .. "\nUses assigned AI Spots in list order instead of randomly. Ignored for infinite spots.")

        ImGui.SameLine()
        local changed
        period.quantity, changed = style.trackedIntInput(self.object, "##quantity", period.quantity, 0, 9999, 85, 1, 10)
        if changed then
            period.quantity = math.floor(period.quantity)
        end
        style.tooltip("Quantity: " .. tostring(period.quantity) .. "\nNPC slots active during this period. Use 0 to spawn no one.")
    else
        style.drawIconLabelRow(nil, string.format("[%d] %s", periodKey, periodLabel))
        if isDuplicateHour then
            ImGui.SameLine()
            style.styledText(IconGlyphs.AlertOutline, style.warnColor)
            style.tooltip(PERIOD_HOUR_DUPLICATE_TOOLTIP)
        end
        ImGui.SameLine()
        ImGui.Dummy(8 * style.viewSize, 0)
        ImGui.SameLine()
        style.drawIconLabelRow(nil, string.format("%d NPC%s", period.quantity, period.quantity == 1 and "" or "s"))
        style.tooltip(string.format(
            "This period has %d NPC slot%s.",
            period.quantity,
            period.quantity == 1 and "" or "s"
        ))
        ImGui.SameLine()
        ImGui.Dummy(8 * style.viewSize, 0)
        ImGui.SameLine()
        local linkCount = linkMode == "nodeRef" and #period.spotNodeRefs or #period.markings
        style.drawIconLabelRow(linkMode == "nodeRef" and IconGlyphs.PoundBoxOutline or IconGlyphs.TagMultiple, tostring(linkCount))
        style.tooltip(string.format(
            "This period has %d %s%s.",
            linkCount,
            linkMode == "nodeRef" and "node ref" or "marking",
            linkCount == 1 and "" or "s"
        ))
    end

    local duplicateClicked, deleteClicked = drawDuplicateDeleteButtons("duplicatePeriod", "deletePeriod", {
        duplicateDisabled = nextFreeHour == nil,
        duplicateTooltip = nextFreeHour ~= nil
            and string.format("Duplicate, as \"%s\"", self.periodEnums[nextFreeHour + 1])
            or PERIOD_HOURS_EXHAUSTED_TOOLTIP
    })
    if duplicateClicked then
        history.addAction(history.getElementChange(self.object))
        local copy = utils.deepcopy(periods[periodKey])
        copy.hour = nextFreeHour
        table.insert(periods, copy)
    end
    if deleteClicked then
        history.addAction(history.getElementChange(self.object))
        table.remove(periods, periodKey)
        self.hierarchyOpen[periodHierarchyKey] = nil
        return true
    end

    if periodOpen then
        ImGui.Indent(hierarchyIndent())
        ImGui.Dummy(0, 4 * style.viewSize)

        local nodeRefsLabel, nodeRefsHiddenText = style.resolveActionLabel(IconGlyphs.PoundBoxOutline, "NodeRefs", "periodLinkNodeRef", nil, true)
        if style.switchTabButton(nodeRefsLabel, linkMode == "nodeRef", 120 * style.viewSize, 0) then
            linkMode = "nodeRef"
        end
        style.tooltipActionLabel(nodeRefsHiddenText)
        ImGui.SameLine()

        local markingsLabel, markingsHiddenText = style.resolveActionLabel(IconGlyphs.TagMultiple, "Markings", "periodLinkMarking", nil, true)
        if style.switchTabButton(markingsLabel, linkMode == "marking", 120 * style.viewSize, 0) then
            linkMode = "marking"
        end
        style.tooltipActionLabel(markingsHiddenText)
        self.periodLinkMode[modeKey] = linkMode

        if linkMode == "nodeRef" then
            self:drawSpotNodeRefs(period)
        else
            self:drawMarkings(period)
        end

        ImGui.Unindent(hierarchyIndent())
    end

    return false
end

function community:drawPhasePeriods(phase, phaseHierarchyKey)
    local periodsHeader = style.resolveActionLabelNoIconOnly(IconGlyphs.ClockOutline, "Time Periods", nil)
    drawSectionHeader(periodsHeader, #phase.timePeriods)
    ImGui.SameLine()
    local nextFreeHour = getFirstUnusedPeriodHour(phase.timePeriods, #self.periodEnums)
    ImGui.BeginDisabled(nextFreeHour == nil)
    if ImGui.Button("+##addPeriod") then
        history.addAction(history.getElementChange(self.object))
        table.insert(phase.timePeriods, {
            hour = nextFreeHour,
            isSequence = false,
            markings = {},
            quantity = 1,
            spotNodeRefs = {}
        })
    end
    ImGui.EndDisabled()
    style.tooltip(
        nextFreeHour ~= nil
            and string.format("Add time period, as \"%s\"", self.periodEnums[nextFreeHour + 1])
            or PERIOD_HOURS_EXHAUSTED_TOOLTIP,
        ImGuiHoveredFlags.AllowWhenDisabled
    )

    for periodKey, _ in pairs(phase.timePeriods) do
        ImGui.PushID(periodKey)

        local period = phase.timePeriods[periodKey]
        local periodHierarchyKey = phaseHierarchyKey .. "/period:" .. tostring(period)
        local deleted = self:drawPeriod(phase.timePeriods, periodKey, periodHierarchyKey)

        ImGui.PopID()
        if deleted then
            break
        end
    end
end

function community:drawPhases(entryKey, entry, entryHierarchyKey)
    drawSectionHeader("Phases", #entry.phases)
    ImGui.SameLine()
    if ImGui.Button("+##addPhase") then
        history.addAction(history.getElementChange(self.object))
        local nextPhaseIndex = #entry.phases + 1
        table.insert(entry.phases, {
            phaseName = getUniqueName(entry.phases, "phaseName", string.format("phase_%d", nextPhaseIndex)),
            appearances = { "default" },
            alwaysSpawned = self:getDefaultAlwaysSpawned(),
            timePeriods = {}
        })
    end
    style.tooltip("Add phase")

    for key, phase in pairs(entry.phases) do
        ImGui.PushID(key)

        phase.appearances = phase.appearances or { "default" }
        phase.timePeriods = phase.timePeriods or {}
        phase.phaseName = sanitizeValue(phase.phaseName)
        -- Only an absent value falls back to the area type's default, so an authored one is kept.
        if phase.alwaysSpawned == nil then
            phase.alwaysSpawned = self:getDefaultAlwaysSpawned()
        else
            phase.alwaysSpawned = phase.alwaysSpawned == true
        end
        self:drawHierarchyRowBackground("phase")

        local phaseHierarchyKey = entryHierarchyKey .. "/phase:" .. tostring(phase)
        local phaseOpen = self:getHierarchyState(phaseHierarchyKey, false)
        if drawHierarchyDisclosureButton("phaseHierarchy", phaseOpen, "phase") then
            phaseOpen = not phaseOpen
            self.hierarchyOpen[phaseHierarchyKey] = phaseOpen
        end
        self:drawContext(key, entry.phases, {
            prepareDuplicate = function(copy)
                copy.phaseName = getUniqueName(entry.phases, "phaseName", copy.phaseName)
            end
        })

        ImGui.SameLine()
        if phaseOpen then
            style.drawIconLabelRow(nil, string.format("[%d]", key))
            ImGui.SameLine()
            local phaseNameCommitted
            phase.phaseName, _, phaseNameCommitted = style.trackedTextField(self.object, "##phaseName", phase.phaseName, "default", 120)
            if phaseNameCommitted then
                phase.phaseName = getUniqueName(entry.phases, "phaseName", phase.phaseName, key)
            end
        else
            local phaseNameLabel = phase.phaseName ~= "" and phase.phaseName or "default"
            style.drawIconLabelRow(nil, string.format("[%d] %s", key, phaseNameLabel))
            ImGui.SameLine()
            ImGui.Dummy(8 * style.viewSize, 0)
            ImGui.SameLine()

            style.drawIconLabelRow(IconGlyphs.Hanger, tostring(#phase.appearances))
            style.tooltip(string.format(
                "This phase has %d appearance option%s.",
                #phase.appearances,
                #phase.appearances == 1 and "" or "s"
            ))
            ImGui.SameLine()
            ImGui.Dummy(8 * style.viewSize, 0)
            ImGui.SameLine()

            style.drawIconLabelRow(IconGlyphs.ClockOutline, tostring(#phase.timePeriods))
            style.tooltip(string.format(
                "This phase has %d time period%s.",
                #phase.timePeriods,
                #phase.timePeriods == 1 and "" or "s"
            ))
        end

        local duplicateClicked, deleteClicked = drawDuplicateDeleteButtons("duplicatePhase", "deletePhase")
        if duplicateClicked then
            history.addAction(history.getElementChange(self.object))
            local copy = utils.deepcopy(entry.phases[key])
            copy.phaseName = getUniqueName(entry.phases, "phaseName", copy.phaseName)
            table.insert(entry.phases, copy)
        end
        if deleteClicked then
            history.addAction(history.getElementChange(self.object))
            table.remove(entry.phases, key)
            self.hierarchyOpen[phaseHierarchyKey] = nil
            ImGui.PopID()
            break
        end

        if phaseOpen then
            ImGui.Indent(hierarchyIndent())
            ImGui.Dummy(0, 4 * style.viewSize)
            style.mutedText("Always Spawned")
            style.tooltip("Spawns this phase's NPCs even when there are not enough workspots.")
            ImGui.SameLine()
            phase.alwaysSpawned, _ = style.trackedCheckbox(self.object, "##alwaysSpawned", phase.alwaysSpawned)
            ImGui.Dummy(0, 8 * style.viewSize)
            self:drawPhaseAppearances(entryKey, key, entry, phase)
            ImGui.Dummy(0, 8 * style.viewSize)
            self:drawPhasePeriods(phase, phaseHierarchyKey)
            ImGui.Dummy(0, 4 * style.viewSize)
            ImGui.Unindent(hierarchyIndent())
        end

        ImGui.PopID()
    end
end

function community:drawEntries()
    ensureCharacterRecordsLoaded()

    style.pushButtonNoBG(true)
    ImGui.BeginDisabled(#self.entries == 0)
    if ImGui.Button(IconGlyphs.CollapseAllOutline .. "##communityFoldAll") then
        self:setHierarchyStateForAll(false)
    end
    style.tooltip("Fold all groups")
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.ExpandAllOutline .. "##communityExpandAll") then
        self:setHierarchyStateForAll(true)
    end
    style.tooltip("Expand all groups")
    ImGui.EndDisabled()
    style.pushButtonNoBG(false)
    ImGui.Spacing()

    ImGui.Unindent(hierarchyIndent())
    drawSectionHeader("Entries", #self.entries)
    ImGui.SameLine()
    if ImGui.Button("+##addEntry") then
        history.addAction(history.getElementChange(self.object))
        local nextEntryIndex = #self.entries + 1
        table.insert(self.entries, {
            entryName = getUniqueName(self.entries, "entryName", string.format("entry_%d", nextEntryIndex)),
            characterRecordId = "Character.Judy",
            initialPhaseName = "default",
            entryActiveOnStart = self:getDefaultEntryActiveOnStart(),
            spawnInView = true,
            initializers = {},
            phases = {}
        })
    end
    style.tooltip("Add entry")
    self.hierarchyBaseCursorX = ImGui.GetCursorPosX()

    for key, entry in pairs(self.entries) do
        ImGui.PushID(key)
        local entryKey = tostring(key)

        entry.phases = entry.phases or {}
        entry.entryName = sanitizeValue(entry.entryName)
        entry.characterRecordId = sanitizeValue(entry.characterRecordId)
        entry.initialPhaseName = sanitizeValue(entry.initialPhaseName)
        entry.initializers = entry.initializers or {}
        -- Only an absent value falls back to the area type's default, so an authored one is kept.
        if entry.entryActiveOnStart == nil then
            entry.entryActiveOnStart = self:getDefaultEntryActiveOnStart()
        else
            entry.entryActiveOnStart = entry.entryActiveOnStart ~= false
        end
        entry.spawnInView = entry.spawnInView ~= false
        local phaseOptions, defaultInitialPhase, phaseNames = buildInitialPhaseOptions(entry.phases)
        if #phaseNames == 0 then
            entry.initialPhaseName = "default"
            self.entryInitialPhaseTouched[entryKey] = false
        else
            local hasSelection = utils.indexValue(phaseOptions, entry.initialPhaseName) ~= -1
            local untouchedDefault = entry.initialPhaseName == "default" and not self.entryInitialPhaseTouched[entryKey]
            if entry.initialPhaseName == "" or not hasSelection or untouchedDefault then
                entry.initialPhaseName = defaultInitialPhase
                self.entryInitialPhaseTouched[entryKey] = false
            end
        end
        self:drawHierarchyRowBackground("entry")

        local entryHierarchyKey = "entry:" .. tostring(entry)
        local entryOpen = self:getHierarchyState(entryHierarchyKey, false)
        if drawHierarchyDisclosureButton("entryHierarchy", entryOpen, "entry") then
            entryOpen = not entryOpen
            self.hierarchyOpen[entryHierarchyKey] = entryOpen
        end
        self:drawContext(key, self.entries, {
            prepareDuplicate = function(copy)
                copy.entryName = getUniqueName(self.entries, "entryName", copy.entryName)
            end
        })

        ImGui.SameLine()
        if entryOpen then
            style.drawIconLabelRow(nil, string.format("[%d]", key))
            ImGui.SameLine()
            local entryNameCommitted
            entry.entryName, _, entryNameCommitted = style.trackedTextField(self.object, "##entryName", entry.entryName, "name", 120)
            if entryNameCommitted then
                entry.entryName = getUniqueName(self.entries, "entryName", entry.entryName, key)
            end

            ImGui.SameLine()
            style.mutedText(IconGlyphs.AlphaRBoxOutline)
            ImGui.SameLine()
            local recordSearch = self.entryRecordSearch[entryKey] or ""
            local recordOptions = buildSelectorOptions(characterRecords, entry.characterRecordId)
            entry.characterRecordId, recordSearch, _ = style.trackedSearchDropdown(
                "##characterRecordId",
                "Search character record...",
                entry.characterRecordId,
                recordSearch,
                recordOptions,
                {
                    element = self.object,
                    width = 160,
                    matchContentWidth = true,
                    allowCustom = true,
                    tooltip = "Choose a character record or enter a custom TweakDBID."
                }
            )
            self.entryRecordSearch[entryKey] = recordSearch

            ImGui.SameLine()
            if drawIconActionButton(IconGlyphs.CogOutline, "entrySettings", nil) then
                ImGui.OpenPopup("##entrySettingsPopup")
            end
            style.tooltip(string.format(
                "Initial Phase Name: %s\nActive On Start: %s\nSpawn In View: %s",
                entry.initialPhaseName ~= "" and entry.initialPhaseName or "default",
                entry.entryActiveOnStart and "true" or "false",
                entry.spawnInView and "true" or "false"
            ))

            style.constrainPopupToViewport("##entrySettingsPopup")
            if ImGui.BeginPopup("##entrySettingsPopup") then
                local settingsControlX = ImGui.GetCursorPosX()
                    + utils.getTextMaxWidth({ "Initial Phase Name", "Active On Start", "Spawn In View" })
                    + 2 * ImGui.GetStyle().ItemSpacing.x
                local function drawEntrySettingLabel(label)
                    ImGui.AlignTextToFramePadding()
                    style.mutedText(label)
                    ImGui.SameLine()
                    ImGui.SetCursorPosX(settingsControlX)
                end

                drawEntrySettingLabel("Initial Phase Name")
                local phaseSearchKey = entryKey
                local phaseSearch = self.entryInitialPhaseSearch[phaseSearchKey] or ""
                local previousInitialPhase = entry.initialPhaseName
                entry.initialPhaseName, phaseSearch, _ = style.trackedSearchDropdown(
                    "##initialPhaseName",
                    "Search phase...",
                    entry.initialPhaseName,
                    phaseSearch,
                    phaseOptions,
                    {
                        element = self.object,
                        width = 160,
                        matchContentWidth = true,
                        tooltip = #phaseNames == 0
                            and "No phases available, using 'default'."
                            or "Select the phase to start this entry from."
                    }
                )
                if entry.initialPhaseName ~= previousInitialPhase then
                    self.entryInitialPhaseTouched[entryKey] = true
                end
                self.entryInitialPhaseSearch[phaseSearchKey] = phaseSearch

                drawEntrySettingLabel("Active On Start")
                style.tooltip("Starts this entry when the community loads. Otherwise, a script or quest phase must activate it.")
                entry.entryActiveOnStart, _ = style.trackedCheckbox(self.object, "##activeOnStart", entry.entryActiveOnStart)

                drawEntrySettingLabel("Spawn In View")
                style.tooltip("Allows NPCs to appear in view. When off, they wait until the player looks away.")
                entry.spawnInView, _ = style.trackedCheckbox(self.object, "##spawnInView", entry.spawnInView)
                ImGui.EndPopup()
            end
        else
            local entryNameLabel = entry.entryName ~= "" and entry.entryName or "name"
            local recordLabel = getRecordDisplayName(entry.characterRecordId)
            style.drawIconLabelRow(nil, string.format("[%d] %s", key, entryNameLabel))
            ImGui.SameLine()
            ImGui.Dummy(8 * style.viewSize, 0)
            ImGui.SameLine()

            style.drawIconLabelRow(nil, string.format("%d phase%s", #entry.phases, #entry.phases == 1 and "" or "s"))
            ImGui.SameLine()
            ImGui.Dummy(8 * style.viewSize, 0)
            ImGui.SameLine()

            style.drawIconLabelRow(IconGlyphs.AlphaRBoxOutline, recordLabel)
            style.tooltip("Character record assigned to this entry.")
        end

        local duplicateClicked, deleteClicked = drawDuplicateDeleteButtons("duplicateEntry", "deleteEntry")
        if duplicateClicked then
            history.addAction(history.getElementChange(self.object))
            local copy = utils.deepcopy(self.entries[key])
            copy.entryName = getUniqueName(self.entries, "entryName", copy.entryName)
            table.insert(self.entries, copy)
        end
        if deleteClicked then
            history.addAction(history.getElementChange(self.object))
            table.remove(self.entries, key)
            self.hierarchyOpen[entryHierarchyKey] = nil
            self.entryRecordSearch[entryKey] = nil
            self.entryInitialPhaseSearch[entryKey] = nil
            self.entryInitialPhaseTouched[entryKey] = nil
            local searchPrefix = entryKey .. "|"
            for _, searchState in ipairs({ self.initializerVoiceSearch, self.initializerActionSearch, self.initializerSquadSearch }) do
                for searchKey in pairs(searchState) do
                    if searchKey:sub(1, #searchPrefix) == searchPrefix then
                        searchState[searchKey] = nil
                    end
                end
            end
            ImGui.PopID()
            break
        end

        if entryOpen then
            ImGui.Indent(hierarchyIndent())
            ImGui.Dummy(0, 4 * style.viewSize)
            self:drawEntryInitializers(key, entry)
            ImGui.Dummy(0, 8 * style.viewSize)
            self:drawPhases(key, entry, entryHierarchyKey)
            ImGui.Dummy(0, 4 * style.viewSize)
            ImGui.Unindent(hierarchyIndent())
        end

        ImGui.PopID()
    end

    self.hierarchyBaseCursorX = nil
end

function community:draw()
    visualized.draw(self)

    local x = utils.getTextMaxWidth({"Visualize position", "CommunityID (NodeRef)", "Area Type"}) + 4 * ImGui.GetStyle().ItemSpacing.x + ImGui.GetCursorPosX()
    self:drawPreviewCheckbox("Visualize position", x)
    style.tooltip("Show a selectable sphere in editor mode.")

    style.mutedText("Area Type")
    ImGui.SameLine()
    ImGui.SetCursorPosX(x)
    local areaIndex = math.max(0, utils.indexValue(AREA_TYPES, self:getAreaType()) - 1)
    local areaChanged
    areaIndex, areaChanged = style.trackedCombo(self.object, "##communityAreaType", areaIndex, AREA_TYPE_LABELS, 150, {
        tooltip = AREA_TYPE_TOOLTIP
    })
    if areaChanged then
        self.areaType = AREA_TYPES[areaIndex + 1] or DEFAULT_AREA_TYPE
        self.node = self:getNodeType()
    end

    style.mutedText("CommunityID (NodeRef)")
    ImGui.SameLine()
    ImGui.SetCursorPosX(x)
    local nodeRefWidth = style.getMaxWidth(250) - 30
    local changed = false
    self.nodeRef, changed, _ = style.trackedTextField(self.object, "##commID", self.nodeRef, "$/#foobar", nodeRefWidth)
    if changed then
        registry.invalidate()
    end
    ImGui.SameLine()
    style.pushButtonNoBG(true)
    if ImGui.Button(IconGlyphs.ReloadAlert .. "##communityNodeRefGenerate") then
        local generated = registry.generate(self.object)
        if generated ~= self.nodeRef then
            history.addAction(history.getElementChange(self.object))
            self.nodeRef = generated
            registry.invalidate()
        end
    end
    style.pushButtonNoBG(false)
    style.tooltip("Generate a unique NodeRef for this object")

    self:drawEntries()
end

function community:getProperties()
    return self:addNodeProperty(visualized.getProperties(self))
end

function community:export()
    local ref = utils.nodeRefStringToHashString(self.nodeRef)

    local entries = {}

    for _, entry in pairs(self.entries) do
        local phases = {}
        for _, phase in pairs(entry.phases) do
            local periods = {}

            for _, period in pairs(phase.timePeriods) do
                local ids = {}

                for _, ref in pairs(period.spotNodeRefs) do
                    table.insert(ids, {
                        ["$type"] = "worldGlobalNodeID",
                        ["hash"] = utils.nodeRefStringToHashString(ref)
                    })
                end

                table.insert(periods, {
                    ["$type"] = "communityCommunityEntryPhaseTimePeriodData",
                    ["isSequence"] = period.isSequence and 1 or 0,
                    ["periodName"] = {
                        ["$type"] = "CName",
                        ["$storage"] = "string",
                        ["$value"] = self.periodEnums[period.hour + 1]
                    },
                    ["spotNodeIds"] = ids
                })
            end

            table.insert(phases, {
                ["$type"] = "communityCommunityEntryPhaseSpotsData",
                ["entryPhaseName"] = {
                    ["$type"] = "CName",
                    ["$storage"] = "string",
                    ["$value"] = phase.phaseName
                },
                ["timePeriodsData"] = periods
            })
        end

        table.insert(entries, {
            ["$type"] = "communityCommunityEntrySpotsData",
            ["entryName"] = {
                ["$type"] = "CName",
                ["$storage"] = "string",
                ["$value"] = entry.entryName
            },
            ["phasesData"] = phases
        })
    end

    local data = visualized.export(self)
    data.type = self:getNodeType()
    data.data = {
        ["sourceObjectId"] = {
            ["$type"] = "entEntityID",
            ["hash"] = ref
        },
        ["area"] = {
            ["Data"] = {
                ["$type"] = "communityArea",
                ["entriesData"] = entries
            }
        }
    }

    -- Only the streamable node class has this property, and every shipped one sets it. Left unset
    -- it defaults to 0 and the community never streams in.
    if data.type == "worldCompiledCommunityAreaNode_Streamable" then
        data.data["streamingDistance"] = self.primaryRange
    end

    return data
end

return community
