local builder = require("modules/utils/game/entityBuilder")
local logger = require("modules/utils/core/logger")
local luaLiteral = require("modules/utils/data/luaLiteral")

---Animation catalogue for the NPC pose preview: the shipped vanilla index (`data/static/poses/vanilla/`, one
---file per rig), pose packs (`.lua` anywhere under `data/poses/`, WB or AMM format, read as data) and the
---pose packs AMM has loaded.
local poses = {}

local VANILLA_DIR = "data/static/poses/vanilla/"
local PACKS_DIR = "data/poses/"
local MANIFEST = "rigs.txt"

---@class PoseClip
---@field name string Animation name.
---@field label string? Display name given by a pose pack.
---@field ms integer? Duration in milliseconds, unknown for AMM-format packs.
---@field rootMotion boolean

---@class PosePack
---@field name string Pack name (`category`).
---@field modder string Author (`modder`).
---@field file string? Pack file below `data/poses/`, nil for packs read from AMM.

---@class PoseAnimset
---@field key string Unique key, used to drop duplicates.
---@field path string `.anims` depot path, or the pack entity for AMM-format packs.
---@field tree string Hierarchy path, segments separated by `\`.
---@field ref string Path handed to `WBSetWorkspotAnimation`.
---@field origin string `base`, `plDlc` or `modded`.
---@field rig string Rig path or decimal hash handed to `WBSetWorkspotAnimation`.
---@field clips PoseClip[]
---@field pack PosePack?
---@field device {ent: string, comp: string}? Entity whose own workspot plays the clips (AMM format).

-- AMM rig labels -> rig file name (AMM Modules/anims.lua `Poses.rigs`).
local AMM_RIGS = {
    ["Man Average"] = "man_base",
    ["Big"] = "man_big",
    ["Child"] = "man_child",
    ["Fat"] = "man_fat",
    ["Man Massive"] = "man_massive",
    ["Woman Average"] = "woman_base",
    ["Player Man"] = "player_man_skeleton",
    ["Player Woman"] = "player_woman_skeleton"
}
local AMM_COMPONENT = "amm_workspot_collab"

---@type table<string, {path: string, file: string}>? Rig hash key -> manifest row.
local manifest = nil
---@type table<string, string>? Rig file name -> rig hash key.
local rigKeysByName = nil
---@type table<string, PoseAnimset[]> Rig hash key -> vanilla animsets.
local vanillaByRig = {}
---@type table<string, PoseAnimset[]> Rig hash key -> pose pack animsets.
local packsByRig = {}
---@type table<string, boolean> Rigs only pose packs use.
local packRigs = {}
---@type table<string, boolean> Lowercase entity paths declared by pack files.
local declaredEntities = {}

---@type table? AMM's `Poses.collabAnims` table `ammByRig` was built from.
local ammSource = nil
---@type table<string, PoseAnimset[]>
local ammByRig = {}
local ammCount = 0

local state = { started = false, pending = 0, failed = 0, packs = 0, errors = {} }
local version = 0

---@param hash any
---@return string
local function hashKey(hash)
    return (tostring(hash):gsub("ULL$", ""))
end

---@param path string Lowercase depot path with `\`.
---@return string
local function pathKey(path)
    return hashKey(FNV1a64(path))
end

---Hash key of an `rRef` property, which CET exposes as an opaque value without `.hash`.
---@param object any
---@param property string
---@return string?
local function refHashKey(object, property)
    local ok, hash = pcall(function ()
        local variant = ToVariant(object)
        local value = Reflection.GetClassOf(variant):GetProperty(property):GetValue(variant)
        return ResourceRef.GetHash(ResourceRef.FromVariant(value))
    end)
    if not ok or hash == nil then return nil end

    local key = hashKey(hash)
    return key ~= "0" and key or nil
end

---@param value any
---@return string?
local function text(value)
    if type(value) ~= "string" then return nil end
    value = value:gsub("^%s+", ""):gsub("%s+$", "")
    return value ~= "" and value or nil
end

---@param value string
---@return string
local function treeSegment(value)
    return (value:gsub("[\\/]", "-"))
end

local function loadManifest()
    if manifest then return manifest end
    manifest = {}
    rigKeysByName = {}

    local file = io.open(VANILLA_DIR .. MANIFEST, "r")
    if not file then return manifest end

    for line in file:lines() do
        local rig, name = line:match("^([^\t]+)\t([^\t\r]+)")
        if rig then
            local key = pathKey(rig)
            manifest[key] = { path = rig, file = name }
            rigKeysByName[(rig:match("([^\\]+)%.rig$") or ""):lower()] = key
        end
    end
    file:close()

    return manifest
end

---@param rigKey string
---@return PoseAnimset[]
local function loadVanilla(rigKey)
    if vanillaByRig[rigKey] then return vanillaByRig[rigKey] end

    local animsets = {}
    vanillaByRig[rigKey] = animsets

    local row = loadManifest()[rigKey]
    if not row then return animsets end

    local file = io.open(VANILLA_DIR .. row.file, "r")
    if not file then return animsets end

    local current = nil
    for line in file:lines() do
        local kind = line:byte(1)
        if kind == 65 and current then -- "A"
            local name, ms, rm = line:match("^A\t([^\t]+)\t(%d+)\t(%d)")
            if name then
                current.clips[#current.clips + 1] = { name = name, ms = tonumber(ms), rootMotion = rm == "1" }
            end
        elseif kind == 83 then -- "S"
            local origin, path = line:match("^S\t([^\t]+)\t([^\t\r]+)")
            if path then
                current = {
                    key = path:lower(),
                    path = path,
                    tree = path,
                    ref = path,
                    origin = origin == "ep1" and "plDlc" or "base",
                    rig = row.path,
                    clips = {}
                }
                animsets[#animsets + 1] = current
            end
        end
    end
    file:close()

    return animsets
end

---@param file string
---@param message string
local function addError(file, message)
    state.errors[#state.errors + 1] = string.format("data/poses/%s: %s", file, message)
    logger:warn(string.format("[poses] data/poses/%s: %s", file, message))
end

---@param resource any animAnimSet
---@param only table<string, boolean>? Clip names to keep.
---@param labels table<string, string> Display names by clip name.
---@return PoseClip[]
local function readClips(resource, only, labels)
    local clips = {}
    local seen = {}

    for _, entry in ipairs(resource.animations or {}) do
        local animation = entry and entry.animation
        if animation then
            local name = animation.name and animation.name.value or ""
            local normal = EnumInt(animation.animationType) == 0
            if name ~= "" and name ~= "None" and normal and not seen[name] and (not only or only[name]) then
                seen[name] = true
                clips[#clips + 1] = {
                    name = name,
                    label = labels[name],
                    ms = math.floor((animation.duration or 0) * 1000 + 0.5),
                    rootMotion = animation.motionExtraction ~= nil
                }
            end
        end
    end

    return clips
end

---@param ref string Path or hash text accepted by `builder.registerLoadResource`.
---@param callback fun(resource: any?)
local function loadResource(ref, callback)
    state.pending = state.pending + 1

    local function finish(failed)
        state.pending = state.pending - 1
        if failed then state.failed = state.failed + 1 end
        version = version + 1
    end

    local ok = pcall(function ()
        builder.registerLoadResource(ref, function (resource)
            local success = pcall(callback, resource)
            finish(not success or resource == nil)
        end)
    end)
    if not ok then finish(true) end
end

---@param list any
---@return table<string, boolean>?
local function toSet(list)
    if type(list) ~= "table" or #list == 0 then return nil end
    local set = {}
    for _, name in ipairs(list) do
        if type(name) == "string" then set[name] = true end
    end
    return set
end

---@param ... table?
---@return table<string, string>
local function mergeLabels(...)
    local labels = {}
    for i = 1, select("#", ...) do
        local source = select(i, ...)
        for name, label in pairs(type(source) == "table" and source or {}) do
            if type(name) == "string" and type(label) == "string" then labels[name] = label end
        end
    end
    return labels
end

---Resolves one `animsets` entry of a WB-format pack.
---@param pack PosePack
---@param entry table
---@param packLabels table?
local function resolvePackAnimset(pack, entry, packLabels)
    local path = entry.path
    local group = text(entry.group)
    local only = toSet(entry.clips)
    local labels = mergeLabels(packLabels, entry.names)

    loadResource(path, function (resource)
        if not resource or not resource:IsA("animAnimSet") then
            addError(pack.file, "cannot load " .. path)
            return
        end

        local clips = readClips(resource, only, labels)
        if #clips == 0 then
            addError(pack.file, "no playable clip in " .. path)
            return
        end

        local rigKey = refHashKey(resource, "rig")
        if not rigKey then
            addError(pack.file, "no rig in " .. path)
            return
        end
        local tree = treeSegment(pack.modder) .. "\\" .. treeSegment(pack.name)
        if group then tree = tree .. "\\" .. treeSegment(group) end

        packsByRig[rigKey] = packsByRig[rigKey] or {}
        table.insert(packsByRig[rigKey], {
            key = path:lower(),
            path = path,
            tree = tree .. "\\" .. (path:match("([^\\/]+)$") or path),
            ref = path,
            origin = "modded",
            rig = rigKey,
            clips = clips,
            pack = pack
        })
        if not loadManifest()[rigKey] then packRigs[rigKey] = true end
    end)
end

---Adds AMM-format animations (`rig label -> names`) played through the pack entity's own workspot.
---@param target table<string, PoseAnimset[]>
---@param pack PosePack
---@param entity string
---@param component string
---@param byLabel table
---@param labels table<string, string>?
---@return integer count
local function addDevicePack(target, pack, entity, component, byLabel, labels)
    loadManifest()
    local count = 0

    for label, anims in pairs(type(byLabel) == "table" and byLabel or {}) do
        local rigKey = rigKeysByName[AMM_RIGS[label] or ""]
        if rigKey and type(anims) == "table" then
            local clips = {}
            for _, anim in ipairs(anims) do
                local name = type(anim) == "table" and anim.name or anim
                if type(name) == "string" and name ~= "" then
                    clips[#clips + 1] = { name = name, label = labels and labels[name], ms = nil, rootMotion = false }
                end
            end

            if #clips > 0 then
                target[rigKey] = target[rigKey] or {}
                table.insert(target[rigKey], {
                    key = ("amm|" .. entity .. "|" .. label):lower(),
                    path = entity,
                    tree = treeSegment(pack.modder) .. "\\" .. treeSegment(pack.name),
                    ref = entity,
                    origin = "modded",
                    rig = rigKey,
                    clips = clips,
                    pack = pack,
                    device = { ent = entity, comp = component }
                })
                count = count + #clips
            end
        end
    end

    return count
end

---@param path string Folder with a trailing `/`.
---@param files string[]
local function collectPackFiles(path, files)
    for _, entry in pairs(dir(path) or {}) do
        local name = entry.name or ""
        if entry.type == "directory" then
            collectPackFiles(path .. name .. "/", files)
        elseif name:lower():match("%.lua$") then
            files[#files + 1] = path .. name
        end
    end
end

---@param path string
---@param relative string
local function loadPackFile(path, relative)
    local file = io.open(path, "r")
    if not file then
        addError(relative, "cannot be read")
        return
    end
    local source = file:read("*a")
    file:close()

    local data, err = luaLiteral.parse(source)
    if type(data) ~= "table" then
        addError(relative, err or "does not return a table")
        return
    end

    local pack = {
        name = text(data.category) or relative:gsub("%.lua$", ""),
        modder = text(data.modder) or "Unknown",
        file = relative
    }
    state.packs = state.packs + 1

    local entity = text(data.entity_path)
    if entity then
        declaredEntities[entity:lower()] = true
    end

    if type(data.animsets) == "table" and #data.animsets > 0 then
        for index, entry in ipairs(data.animsets) do
            if type(entry) == "string" then entry = { path = entry } end
            local path = type(entry) == "table" and text(entry.path)
            if path and path:lower():match("%.anims$") then
                entry.path = path
                resolvePackAnimset(pack, entry, data.names)
            else
                addError(relative, string.format("animsets[%d] has no .anims path", index))
            end
        end
    elseif entity and type(data.anims) == "table" then
        if addDevicePack(packsByRig, pack, entity, AMM_COMPONENT, data.anims, mergeLabels(data.names)) == 0 then
            addError(relative, "no animation for a known rig label")
        end
    else
        addError(relative, "needs `animsets`, or `entity_path` + `anims` (AMM format)")
    end
end

---Reads the pose pack files, once per session.
function poses.ensureModdedLoaded()
    if state.started then return end
    state.started = true

    local files = {}
    collectPackFiles(PACKS_DIR, files)
    for _, path in ipairs(files) do
        loadPackFile(path, path:sub(#PACKS_DIR + 1))
    end

    ammSource = nil
    version = version + 1
end

---@return table? collabAnims AMM's live `category -> rig label -> {name, comp, ent}` table.
local function getAmmCollabs()
    local ok, anims = pcall(function ()
        local amm = GetMod("AppearanceMenuMod")
        return amm and amm.Poses and amm.Poses.collabAnims
    end)
    return ok and type(anims) == "table" and anims or nil
end

---Rebuilds AMM's pose packs whenever AMM hands out a new table; packs a WB file declares are skipped.
local function refreshAmm()
    local collabs = getAmmCollabs()
    if collabs == ammSource then return end

    ammSource = collabs
    ammByRig = {}
    ammCount = 0
    version = version + 1
    if not collabs then return end

    for category, byLabel in pairs(collabs) do
        local byEntity = {}
        for label, anims in pairs(type(byLabel) == "table" and byLabel or {}) do
            for _, anim in ipairs(type(anims) == "table" and anims or {}) do
                local entity = anim.comp == AMM_COMPONENT and text(anim.ent)
                if entity and not declaredEntities[entity:lower()] then
                    byEntity[entity] = byEntity[entity] or {}
                    byEntity[entity][label] = byEntity[entity][label] or {}
                    table.insert(byEntity[entity][label], anim.name)
                end
            end
        end

        local pack = { name = tostring(category), modder = "AMM" }
        for entity, anims in pairs(byEntity) do
            ammCount = ammCount + addDevicePack(ammByRig, pack, entity, AMM_COMPONENT, anims)
        end
    end
end

---Rig hash keys of an entity's animated components that have animations.
---@param entity entEntity
---@return string[]
function poses.getEntityRigs(entity)
    local rigs = {}
    local seen = {}
    local known = loadManifest()

    for _, component in pairs(entity:GetComponents()) do
        if component:IsA("entAnimatedComponent") then
            local key = refHashKey(component, "rig")
            if key and not seen[key] and (known[key] or packRigs[key]) then
                seen[key] = true
                rigs[#rigs + 1] = key
            end
        end
    end

    return rigs
end

---Display path of a rig hash key, or the key itself when only a pose pack uses it.
---@param rigKey string
---@return string
function poses.getRigLabel(rigKey)
    local row = loadManifest()[rigKey]
    return row and row.path or rigKey
end

---Vanilla animsets, then pack files, then AMM's packs; later duplicates of a key are dropped.
---@param rigKey string
---@return PoseAnimset[]
function poses.getAnimsets(rigKey)
    local out = {}
    local seen = {}

    for _, source in ipairs({ loadVanilla(rigKey), packsByRig[rigKey] or {}, ammByRig[rigKey] or {} }) do
        for _, animset in ipairs(source) do
            if not seen[animset.key] then
                seen[animset.key] = true
                out[#out + 1] = animset
            end
        end
    end

    return out
end

---@return {started: boolean, pending: integer, failed: integer, packs: integer, errors: string[], ammAvailable: boolean, ammClips: integer}
function poses.getModdedState()
    state.ammAvailable = ammSource ~= nil
    state.ammClips = ammCount
    return state
end

---@return integer version Changes whenever pose pack animsets arrive.
function poses.getVersion()
    refreshAmm()
    return version
end

return poses
