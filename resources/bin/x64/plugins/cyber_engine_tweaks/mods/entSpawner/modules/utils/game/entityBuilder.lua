local cache = require("modules/utils/game/cache")
local utils = require("modules/utils/core/utils")
local task = require("modules/utils/pipeline/tasks")
local intersection = require("modules/utils/editor/intersection")
local logger = require("modules/utils/core/logger")

local ENTITY_BBOX_RESOURCE_CONCURRENCY = 4

local builder = {
    assembleCallbacks = {},
    attachCallbacks = {},
    resourceCallbacks = {}
}

function builder.init()
    Observe('EntityBuilder', 'OnAttached', function(_, event)
        if not event then return end
        if type(event.GetEntity) ~= "function" then return end

        local entity
        pcall(function ()
            entity = event:GetEntity()
        end)

        if not entity then return end

        local idHash = entity:GetEntityID().hash

        if builder.attachCallbacks[tostring(idHash)] then
            builder.attachCallbacks[tostring(idHash)](entity)
            builder.attachCallbacks[tostring(idHash)] = nil
        end
    end)

    Observe('EntityBuilder', 'OnAssemble', function(_, event)
        if not event then return end
        if type(event.GetEntity) ~= "function" then return end

        local entity = event:GetEntity()

        if not entity then return end

        local idHash = entity:GetEntityID().hash

        if builder.assembleCallbacks[tostring(idHash)] then
            builder.assembleCallbacks[tostring(idHash)](entity)
            builder.assembleCallbacks[tostring(idHash)] = nil
        end
    end)

    Observe('EntityBuilder', 'OnResourceReady', function(_, token)
        if type(token) ~= "userdata" then
            logger:warn("[EntityBuilder] Token not userdata")
            return
        end
        if not IsDefined(token) then return end
        if token:IsFailed() or not token:IsFinished() then return end

        if builder.resourceCallbacks[tostring(token:GetHash())] then
            for _, callback in ipairs(builder.resourceCallbacks[tostring(token:GetHash())]) do
                callback(token:GetResource())
            end

            builder.resourceCallbacks[tostring(token:GetHash())] = nil
        end
    end)
end

---Register a callback to be called when the entity with the specified entEntityID is assembled
---@param entityID entEntityID
---@param callback function Gets the entity passed as an argument
function builder.registerAssembleCallback(entityID, callback)
    builder.assembleCallbacks[tostring(entityID.hash)] = callback
end

---Register a callback to be called when the entity with the specified entEntityID is attached
---@param entityID entEntityID
---@param callback function Gets the entity passed as an argument
function builder.registerAttachCallback(entityID, callback)
    builder.attachCallbacks[tostring(entityID.hash)] = callback
end

---Loads the specified resource and calls the callback when it is ready
---@param path string
---@param callback function Gets the resource passed as an argument
function builder.registerLoadResource(path, callback)
    pcall(function ()
        local pathAsHash = loadstring("return " .. path, "")()
        if type(pathAsHash) == "cdata" then
            path = ResRef.FromHash(pathAsHash)
        end
    end)

    local token = Game.GetResourceDepot():LoadResource(path)

    if not token:IsFailed() then
        Game.GetScriptableServiceContainer():GetService("EntityBuilder"):RegisterResourceCallback(token)
        if not builder.resourceCallbacks[tostring(token:GetHash())] then
            builder.resourceCallbacks[tostring(token:GetHash())] = { callback }
        else
            table.insert(builder.resourceCallbacks[tostring(token:GetHash())], callback)
        end
    end
end

---Appearance lists of `.mesh` resources, kept in memory: the cache hands out a deepcopy per call,
---and pickers read the list every frame.
---@type table<string, string[]>
local meshAppearances = {}
---Loads in flight, so a picker drawn every frame queues one load, not one per frame.
---@type table<string, boolean>
local meshAppearancesPending = {}

---@param key string
---@param resRef ResRef
---@param path string?
local function requestMeshAppearances(key, resRef, path)
    meshAppearancesPending[key] = true

    local function complete(apps)
        meshAppearances[key] = apps or {}
        meshAppearancesPending[key] = nil

        -- Same key the mesh spawnable uses. Only the appearance list is written: `addMeshResource`
        -- would also stamp a bounding box this never measured.
        if path and path ~= "" then
            cache.addValue(path .. "_apps", meshAppearances[key])
        end
    end

    -- A token for a resource that is not in the depot never fires its callback.
    local depot = Game.GetResourceDepot()
    local exists = false
    if depot then
        pcall(function () exists = depot:ResourceExists(resRef) end)
    end
    if not exists then
        complete({})
        return
    end

    local ok = pcall(function ()
        builder.registerLoadResource(resRef, function (resource)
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

---Appearance names of a `.mesh`. Nil while loading: the first call queues the load.
---@param key string Depot path, or the hash string when the path is not known
---@param path string? Depot path, for the persistent cache
---@param resRef ResRef? Built from `path` when omitted
---@return string[]?
function builder.getMeshAppearances(key, path, resRef)
    local known = meshAppearances[key]
    if known then return known end

    if path and path ~= "" then
        local cached = cache.getValue(path .. "_apps")
        if type(cached) == "table" then
            meshAppearances[key] = cached
            return cached
        end
    end

    if not meshAppearancesPending[key] then
        resRef = resRef or ResRef.FromString(path)
        requestMeshAppearances(key, resRef, path)
    end

    return meshAppearances[key]
end

---Chunk material names of `.mesh` resources, per appearance name, in appearance order.
---@type table<string, { names: string[], materials: table<string, string[]> }>
local meshChunks = {}
---@type table<string, boolean>
local meshChunksPending = {}

---Chunk material names per appearance of a `.mesh`, one entry per chunk (bit of a chunk mask).
---Nil while loading: the first call queues the load. Empty `names` if the mesh cannot be read.
---@param key string Depot path, or the hash string when the path is not known
---@param resRef ResRef? Built from `key` when omitted
---@return { names: string[], materials: table<string, string[]> }?
function builder.getMeshChunks(key, resRef)
    local known = meshChunks[key]
    if known or meshChunksPending[key] then return known end

    meshChunksPending[key] = true
    local function complete(info)
        meshChunks[key] = info or { names = {}, materials = {} }
        meshChunksPending[key] = nil
    end

    local ok = pcall(function ()
        if not resRef then
            resRef = key:match("^%d+$") and ResRef.FromHash(loadstring("return " .. key .. "ULL", "")()) or ResRef.FromString(key)
        end
        if not Game.GetResourceDepot():ResourceExists(resRef) then
            complete()
            return
        end

        builder.registerLoadResource(resRef, function (resource)
            local info = { names = {}, materials = {} }

            pcall(function ()
                for _, appearance in ipairs(resource.appearances or {}) do
                    local name = appearance.name.value
                    local materials = {}
                    for _, material in ipairs(appearance.chunkMaterials or {}) do
                        table.insert(materials, material.value)
                    end

                    table.insert(info.names, name)
                    info.materials[name] = materials
                end
            end)

            complete(info)
        end)
    end)

    if not ok then
        complete()
    end

    return meshChunks[key]
end

---Drops the in-memory appearance and chunk lists, so an archive reload is picked up.
function builder.invalidateMeshAppearances()
    meshAppearances = {}
    meshAppearancesPending = {}
    meshChunks = {}
    meshChunksPending = {}
end

---Gets the positional and rotational offset of a component, relative to the owner entity
---@param component entIComponent
function builder.getComponentOffset(entity, component)
    local localToWorld = component:GetLocalToWorld()

    local posDiff = utils.subVector(localToWorld:GetTranslation(), entity:GetWorldPosition())

    if Vector4.Length(posDiff) > 250 then
        posDiff = Vector4.new(0, 0, 0)
    end

    local rotDiff = Quaternion.MulInverse(localToWorld:GetRotation():ToQuat(), entity:GetWorldOrientation())

    local offset = WorldTransform.new()
    offset:SetPosition(posDiff)
    offset:SetOrientation(rotDiff)

    return offset
end

function builder.shouldUseMesh(component)
    local enabled = component:IsEnabled()
    local isDestruction = component:IsA("entPhysicalDestructionComponent")
    local isMesh = component:IsA("entMeshComponent") or component:IsA("entSkinnedMeshComponent")
    local ignore = false
    local meshExists = false

    if isMesh or isDestruction then
        local path = ResRef.FromHash(component.mesh.hash):ToString()
        ignore = path:match("base\\spawner") or path:match("base\\amm_props\\mesh\\invis_")
        meshExists = Game.GetResourceDepot():ResourceExists(ResRef.FromHash(component.mesh.hash))
    end

    return { use = enabled and isMesh and meshExists and not ignore, meshExists = meshExists, isDestruction = isDestruction }
end

---Gets the bounding box of an entity, if not yet loaded, it will load the meshes and cache their bboxes
---@param entity entEntity
---@param callback function Gets a table with the bounding box and a table with the meshes
function builder.getEntityBBox(entity, callback)
    local entityPath = ResRef.ToString(entity:GetTemplatePath())
    entityPath = entityPath == "" and tostring(entity:GetTemplatePath():GetHash()) or entityPath
    local components = entity:GetComponents()
    local meshes = {}
    local bBoxPoints = {}

    local meshesTask = task:new()

    for _, component in ipairs(components) do
        local okUse, use = pcall(function ()
            return builder.shouldUseMesh(component)
        end)

        if not okUse or type(use) ~= "table" then
            goto continue
        end

        if use.use or (use.isDestruction and use.meshExists) then
            local path = ResRef.FromHash(component.mesh.hash):ToString()
            if path == "" then
                path = tostring(component.mesh.hash)
            end

            meshesTask:addTask(function ()
                local okOffset, offset = pcall(function ()
                    return builder.getComponentOffset(entity, component)
                end)
                if not okOffset or not offset then
                    -- logger:info("[entityBuilder] STALE COMPONENT: failed offset for mesh " .. path)
                    meshesTask:taskCompleted()
                    return
                end

                -- logger:info("[entityBuilder] task for mesh " .. path)

                cache.tryGet(path .. "_bBox_max", path .. "_bBox_min", path .. "_collision")
                .notFound(function (task)
                    -- logger:info("[entityBuilder] MISSING: BBOX for mesh " .. path)

                    builder.registerLoadResource(path, function(resource)
                        local min = resource.boundingBox.Min
                        local max = resource.boundingBox.Max

                        local collision = false
                        for _, param in pairs(resource.parameters) do
                            if param:IsA("meshMeshParamPhysics") then
                                collision = true
                                break
                            end
                        end

                        cache.addValue(path .. "_bBox_max", utils.fromVector(max))
                        cache.addValue(path .. "_bBox_min", utils.fromVector(min))
                        cache.addValue(path .. "_collision", collision)

                        -- logger:info("[entityBuilder] LOADED: BBOX for mesh " .. path)

                        task:taskCompleted()
                    end)
                end)
                .found(function ()
                    local okComponentData, componentData = pcall(function ()
                        local localToWorld = component:GetLocalToWorld()
                        local meshAppearance = component.meshAppearance and component.meshAppearance.value or "default"
                        return {
                            originalScale = Vector4.Vector3To4(component.visualScale or Vector3.new(1, 1, 1)),
                            isPhysical = component:IsA("entPhysicalMeshComponent") or component:IsA("entPhysicalDestructionComponent"),
                            meshAppearance = meshAppearance,
                            localToWorld = localToWorld
                        }
                    end)
                    if not okComponentData or not componentData then
                        -- logger:info("[entityBuilder] STALE COMPONENT: failed data extraction for mesh " .. path)
                        meshesTask:taskCompleted()
                        return
                    end

                    local originalScale = componentData.originalScale
                    local scalingFactor = intersection.getResourcePathScalingFactor(path, originalScale)
                    local scale = utils.multVecXVec(originalScale, scalingFactor)
                    local meshResource = cache.getMeshResource(path)
                    local cachedMin = meshResource and meshResource.bBoxMin or cache.getValue(path .. "_bBox_min")
                    local cachedMax = meshResource and meshResource.bBoxMax or cache.getValue(path .. "_bBox_max")
                    local min = utils.multVecXVec(ToVector4(cachedMin), scale)
                    local max = utils.multVecXVec(ToVector4(cachedMax), scale)

                    table.insert(bBoxPoints, utils.addVector(
                        offset:GetOrientation():Transform(min),
                        offset:GetWorldPosition():ToVector4()
                    ))
                    table.insert(bBoxPoints, utils.addVector(
                        offset:GetOrientation():Transform(max),
                        offset:GetWorldPosition():ToVector4()
                    ))

                    table.insert(meshes, {
                        position = offset:GetWorldPosition():ToVector4(),
                        rotation = offset:GetOrientation(),
                        bbox = {
                            min = min,
                            max = max
                        },
                        path = path,
                        originalScale = originalScale,
                        collision = cache.getValue(path .. "_collision") and componentData.isPhysical,
                        app = componentData.meshAppearance,
                        globalPosition = componentData.localToWorld:GetTranslation(),
                        globalRotation = componentData.localToWorld:GetRotation()
                    })

                    -- logger:info("[entityBuilder] FOUND: BBOX for mesh " .. path)
                    -- logger:info("[entityBuilder] " .. meshesTask.tasksTodo - 1 .. " Meshes todo for " .. entityPath)
                    meshesTask:taskCompleted()
                end)
            end)
        end

        ::continue::
    end

    meshesTask:onFinalize(function ()
        -- logger:info("[entityBuilder] onFinalize BBOX for entity " .. entityPath)
        local bboxMin, bboxMax = utils.getVector4BBox(bBoxPoints)
        callback({ bBox = { min = bboxMin, max = bboxMax }, meshes = meshes }) -- Keep mesh for more accurate bbox check for entity
    end)

    -- A fully serial queue made cold previews wait for every component resource in
    -- sequence. Keep resource pressure bounded while allowing independent meshes
    -- to warm concurrently.
    meshesTask:runConcurrent(ENTITY_BBOX_RESOURCE_CONCURRENCY)
end

return builder
