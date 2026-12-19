local utils = require("modules/utils/core/utils")
local entityBuilder = require("modules/utils/game/entityBuilder")
local settings = require("modules/utils/core/settings")
local config = require("modules/utils/core/config")
local Cron = require("modules/utils/vendor/Cron")
local logger = require("modules/utils/core/logger")

local amm = {
    importing = false,
    progress = 0,
    total = 0
}

local area = "base\\amm_props\\entity\\ambient_area_light"
local point = "base\\amm_props\\entity\\ambient_point_light"
local spot = "base\\amm_props\\entity\\ambient_spot_light"

local componentNames = { "Light0275", "Light7460", "Light5050", "Light1783", "Light5638", "amm_light", "Light5520", "Light7161", "Light0034", "Light2702", "Light1460", "Light6337", "Light2103", "Light6270", "Light5424", "Light7002", "L_Main", "Light6234", "LT_Point", "LT_Spot", "Light6765", "Light4716", "Light_Main8854", "Light_Main", "Light", "Light_Glow", "head_light_left_01", "head_light_right_01", "Mesh4713", "Light_DistantLight" }

---@param spawnUI spawnUI
---@param AMM table
function amm.generateProps(spawnUI, AMM, spawner)
    local props = AMM.API.GetAMMProps()

    local propsService = require("modules/utils/pipeline/tasks"):new()

    for _, prop in pairs(props) do
        propsService:addTask(function ()
            local new = require("modules/classes/editor/spawnableElement"):new(spawnUI)
            new.spawnable = require("modules/classes/spawn/entity/ammEntity"):new()
            new.spawnable:loadSpawnData({ spawnData = prop.path }, Vector4.new(0, 0, 0, 0), EulerAngles.new(0, 0, 0))
            new.name = new.spawnable:generateName(prop.name)

            local name = utils.createFileName(prop.name)
            if name == "" then
                name = "unnamed"
            end

            config.saveFile("data/spawnables/entity/amm/" .. name .. ".json", new:serialize())

            amm.progress = amm.progress + 1
            propsService:taskCompleted()
        end)
    end

    amm.importing = true
    amm.total = #props
    amm.progress = 0

    propsService.taskDelay = 0.01
    propsService:run(true)

    propsService:onFinalize(function ()
        spawnUI.loadSpawnData(spawner)
        amm.importing = false
    end)
end

local function getAMMLightByID(lights, id)
    if type(lights) ~= "table" then
        return nil
    end

    for _, light in pairs(lights) do
        if light.uid == id then
            return light
        end
    end
end

local function generateElement(savedUI, data)
    local element = require("modules/classes/editor/spawnableElement"):new(savedUI)
    element.name = data.name

    return element
end

local function generateGroup(savedUI, name, parent)
    local group = require("modules/classes/editor/positionableGroup"):new(savedUI)
    group.name = name

    if parent then
        group:setParent(parent)
    end

    return group
end

local function CRUIDToString(id)
    return tostring(CRUIDToHash(id)):gsub("ULL", "")
end

local function convertLight(propData, data)
    local lightData = getAMMLightByID(data.lights, propData.uid)

    local spawnData = {}
    spawnData.color = loadstring("return " .. lightData.color, "")()
    spawnData.color = {spawnData.color[1], spawnData.color[2], spawnData.color[3]}
    spawnData.intensity = lightData.intensity
    local angles = loadstring("return " .. lightData.angles, "")()
    spawnData.innerAngle = angles.inner
    spawnData.outerAngle = angles.outer
    spawnData.radius = lightData.radius

    if propData.path:match(area) then
        spawnData.lightType = 2
    elseif propData.path:match(point) then
        spawnData.lightType = 0
    else
        spawnData.lightType = 1
    end

    local fixedRotation = EulerAngles.new(-90.23202, -65.13491, -90.25572)
    local fixedPosition = Vector4.new(0.061408997, -0.05025482, -0.21749115, 1)
    fixedPosition = propData.rot:ToQuat():Transform(fixedPosition)

    local light = require("modules/classes/spawn/light/light"):new()
    light:loadSpawnData(spawnData, utils.addVector(propData.pos, fixedPosition), utils.addEuler(fixedRotation, propData.rot))

    return light
end

local function convertProp(propData)
    local spawnable = require("modules/classes/spawn/entity/entityTemplate"):new()
    spawnable:loadSpawnData({
        spawnData = propData.path,
        app = propData.app
    }, propData.pos, propData.rot)

    return spawnable
end

local function extractPropData(prop)
    local location = loadstring("return " .. prop.pos, "")()
    -- Presets store an unset scale either as "nil" or by omitting the field
    local scale = loadstring("return " .. (prop.scale or "nil"), "")()
    local pos = Vector4.new(location.x, location.y, location.z, 0)
    local rot = EulerAngles.new(location.roll, location.pitch, location.yaw)
    if scale == nil then
        scale = Vector4.new(100, 100, 100, 0)
    else
        scale = Vector4.new(scale.x, scale.y, scale.z, 0)
    end

    -- Holy mother of clusterfucks
    if pos:Distance(scale) < 100 then
        scale = Vector4.new(100, 100, 100, 0)
    end

    return { pos = pos, rot = rot, scale = scale, path = prop.template_path, app = prop.app, uid = prop.uid, name = prop.name }
end

local function setInstanceDataMesh(entity, propData, spawnable)
    for _, component in pairs(entity:GetComponents()) do
        local use = entityBuilder.shouldUseMesh(component)
        if use.use and component:IsA("entMeshComponent") and CRUIDToString(component.id) ~= "0" then
            local change = {}
            if propData.scale.x == 0 and propData.scale.y == 0 and propData.scale.z == 0 then
                change = { chunkMask = "0" }
            else
                change = {
                    visualScale = {
                        ["$type"] = "Vector3",
                        X = propData.scale.x / 100,
                        Y = propData.scale.y / 100,
                        Z = propData.scale.z / 100
                    }
                }
            end

            spawnable.instanceDataChanges[tostring(CRUIDToHash(component.id)):gsub("ULL", "")] = change
        end
    end
end

local function setInstanceDataLight(entity, lightData, spawnable)
    for _, name in pairs(componentNames) do
        local component = entity:FindComponentByName(name)
        if component and CRUIDToString(component.id) ~= "0" then
            local angles = loadstring("return " .. lightData.angles, "")()
            local color = loadstring("return " .. lightData.color, "")()

            local change = {
                color = {
                    ["$type"] = "Color",
                    Red = math.min(255, math.floor(color[1] * 255)),
                    Green = math.min(255, math.floor(color[2] * 255)),
                    Blue = math.min(255, math.floor(color[3] * 255)),
                    Alpha = math.min(255, math.floor(color[4] * 255))
                },
                intensity = lightData.intensity,
                innerAngle = angles.inner,
                outerAngle = angles.outer,
                radius = lightData.radius
            }

            spawnable.instanceDataChanges[tostring(CRUIDToHash(component.id)):gsub("ULL", "")] = change
            break -- idek wth AMM is doing, only sets properties for first component
        end
    end
end

local componentWhitelist = {
    "entColliderComponent",
    "gameVisionModeComponent",
    "entLocalizationStringComponent",
    "entMeshComponent",
    "entPhysicalDestructionComponent",
    "gameaudioSoundComponent",
    "gameScanningComponent",
    "StimBroadcasterComponent",
    "gameTargetingComponent",
    "DisassemblableComponent"
}

function amm.canConvertToMesh(spawnable, entity)
    if #spawnable.meshes ~= 1 then
        return false
    end

    if spawnable.meshes[1].collision then
        return false
    end

    if not (entity:IsExactlyA("entEntity") or entity:IsA("gameObject") or entity:IsA("gameItemObject")) then
        return false
    end

    if entity:FindComponentByName("amm_prop_slot1") then
        return true
    end

    for _, component in pairs(entity:GetComponents()) do
        for _, name in pairs(componentWhitelist) do
            if not component:IsA(name) then
                return false
            end
        end
    end

    return true
end

local function callOptional(callback, ...)
    if type(callback) ~= "function" then
        return
    end

    local ok, err = pcall(callback, ...)
    if not ok then
        logger:error(string.format("[AMMImport] Callback failed: %s", tostring(err)))
    end
end

local AMM_IMPORT_REPORT_SAMPLE_LIMIT = math.huge

---@param sample any
---@return any
local function normalizeIssueSample(sample)
    if sample == nil then
        return nil
    end

    if type(sample) == "table" then
        return sample
    end

    return {
        message = tostring(sample)
    }
end

---@param report table
---@param issueKey string
---@param sample any
local function recordImportIssue(report, issueKey, sample)
    if type(report) ~= "table" or type(issueKey) ~= "string" or issueKey == "" then
        return
    end

    report.issueCounts[issueKey] = (report.issueCounts[issueKey] or 0) + 1

    local bucket = report.issueSamples[issueKey]
    if not bucket then
        bucket = {
            sampleLimit = report.sampleLimit or AMM_IMPORT_REPORT_SAMPLE_LIMIT,
            truncated = 0,
            samples = {}
        }
        report.issueSamples[issueKey] = bucket
    end

    local normalizedSample = normalizeIssueSample(sample)
    if normalizedSample == nil then
        return
    end

    local cap = math.max(1, tonumber(bucket.sampleLimit) or AMM_IMPORT_REPORT_SAMPLE_LIMIT)
    if #bucket.samples < cap then
        table.insert(bucket.samples, normalizedSample)
    else
        bucket.truncated = (bucket.truncated or 0) + 1
    end
end

---@class ammImportOptions
---@field shouldCancel function?
---@field onProgress function?
---@field onFinished function?
---@field chunkQuantity number?
---@field timeBudgetMs number?
---@field maxInFlight number?
---@field skipSaveOnCancel boolean?

---@param data table
---@param spawnedUI table
---@param options ammImportOptions?
function amm.importSinglePreset(data, spawnedUI, options)
    options = options or {}
    data = type(data) == "table" and data or {}

    local shouldCancel = options.shouldCancel or function ()
        return false
    end
    local onProgress = options.onProgress
    local onFinished = options.onFinished
    local chunkQuantity = math.max(1, math.floor(tonumber(options.chunkQuantity) or 20))
    local timeBudgetMs = math.max(0.1, tonumber(options.timeBudgetMs) or 2.5)
    local maxInFlight = math.max(1, math.floor(tonumber(options.maxInFlight) or 2))
    local skipSaveOnCancel = options.skipSaveOnCancel ~= false
    local fileName = tostring((data and data.file_name) or "AMM_Preset")

    local vehicles = {}
    for _, vehicle in pairs(config.loadFile("data/static/vehicles.json")) do
        vehicles[vehicle] = true
    end

    local nowMs = function ()
        return os.clock() * 1000
    end

    local finished = false
    local cancelled = false
    local hadErrors = false
    local timer = nil
    local report = {
        sampleLimit = AMM_IMPORT_REPORT_SAMPLE_LIMIT,
        fileStats = {
            fileName = fileName,
            totalProps = 0,
            processed = 0,
            imported = 0,
            skipped = 0,
            failed = 0,
            success = false,
            cancelled = false,
            saveError = nil
        },
        issueCounts = {},
        issueSamples = {}
    }

    local function isCancelled()
        local ok, result = pcall(shouldCancel)
        if not ok then
            hadErrors = true
            logger:error("[AMMImport] Cancel callback failed: " .. tostring(result))
            recordImportIssue(report, "cancel_callback_failed", {
                fileName = fileName,
                detail = tostring(result)
            })
            return false
        end

        return result == true
    end

    local function finish(result)
        if finished then return end
        finished = true

        if timer then
            Cron.Halt(timer)
            timer = nil
        end

        result = result or {}
        result.report = report
        result.fileName = result.fileName or fileName
        report.fileStats.success = result.success == true
        report.fileStats.cancelled = result.cancelled == true
        report.fileStats.saveError = result.saveError and tostring(result.saveError) or nil
        callOptional(onFinished, result)
    end

    local function progress(count)
        callOptional(onProgress, math.max(0, tonumber(count) or 0), fileName)
    end

    local dataProps = data and data.props
    if type(dataProps) ~= "table" then
        logger:warn("[AMMImport] Skipped \"" .. fileName .. "\" because it has no props table.")
        recordImportIssue(report, "missing_props_table", {
            fileName = fileName
        })
        finish({
            success = false,
            cancelled = false,
            fileName = fileName,
            error = "missing_props_table"
        })
        return
    end

    if type(data.lights) ~= "table" then
        data.lights = {}
    end

    local root = generateGroup(spawnedUI, fileName:gsub(".json", ""), nil)
    local props = generateGroup(spawnedUI, "Props", root)
    local lights = generateGroup(spawnedUI, "Lights", root)
    local lightNodes = generateGroup(spawnedUI, "Light Nodes", lights)
    local lightCustom = generateGroup(spawnedUI, "Customized Light Props", lights)
    local scaledProps = generateGroup(spawnedUI, "Scaled Props", root)
    local meshes = generateGroup(spawnedUI, "Meshes", root)

    local total = #dataProps
    report.fileStats.totalProps = total
    local nextIndex = 1
    local inFlight = 0

    local function finalizeIfDone()
        if finished then return end
        if not ((nextIndex > total or cancelled) and inFlight == 0) then return end

        if isCancelled() then
            cancelled = true
        end

        if cancelled and skipSaveOnCancel then
            logger:info("[AMMImport] Cancelled import for \"" .. fileName .. "\" before saving.")
            finish({
                success = false,
                cancelled = true,
                fileName = fileName
            })
            return
        end

        local saved, saveErr = pcall(function ()
            -- Batch import: a preset whose name already belongs to a project takes the next free
            -- file name rather than stopping the run on a modal, or overwriting that project.
            root:save(true, { autoResolveName = true })
        end)

        if saved then
            logger:info("[AMMImport] Imported \"" .. fileName .. "\" from AMM.")
        else
            hadErrors = true
            logger:error("[AMMImport] Failed saving \"" .. fileName .. "\": " .. tostring(saveErr))
            recordImportIssue(report, "save_failed", {
                fileName = fileName,
                detail = tostring(saveErr)
            })
        end

        finish({
            success = saved and not hadErrors,
            cancelled = cancelled,
            fileName = fileName,
            saveError = saveErr
        })
    end

    local function completeOne(outcome)
        report.fileStats.processed = report.fileStats.processed + 1
        if outcome == "imported" then
            report.fileStats.imported = report.fileStats.imported + 1
        elseif outcome == "skipped" then
            report.fileStats.skipped = report.fileStats.skipped + 1
        else
            report.fileStats.failed = report.fileStats.failed + 1
        end
        progress(1)
    end

    local function dispatchProp(prop)
        local parsed, propData = pcall(function ()
            return extractPropData(prop)
        end)

        if not parsed or type(propData) ~= "table" then
            hadErrors = true
            local failedName = tostring(prop and prop.name or "unknown")
            logger:warn("[AMMImport] Failed parsing prop \"" .. failedName .. "\" in \"" .. fileName .. "\": " .. tostring(propData))
            recordImportIssue(report, "prop_parse_failed", {
                fileName = fileName,
                propName = failedName,
                path = tostring(prop and prop.template_path),
                detail = tostring(propData)
            })
            completeOne("failed")
            return
        end

        local o = generateElement(spawnedUI, propData)
        local isLight = getAMMLightByID(data.lights, propData.uid)
        local isAMMLight = propData.path:match(area) or propData.path:match(point) or propData.path:match(spot)
        local isScaled = propData.scale.x ~= 100 or propData.scale.y ~= 100 or propData.scale.z ~= 100
        local isVehicle = vehicles[propData.path]

        if isLight and isAMMLight then
            local okLight, lightOrErr = pcall(function ()
                return convertLight(propData, data)
            end)
            if okLight then
                o.spawnable = lightOrErr
                o.name = o.spawnable:generateName(propData.name)
                o:setParent(lightNodes)
                completeOne("imported")
            else
                hadErrors = true
                logger:warn("[AMMImport] Failed importing light prop \"" .. tostring(propData.name) .. "\": " .. tostring(lightOrErr))
                recordImportIssue(report, "light_import_failed", {
                    fileName = fileName,
                    propName = tostring(propData.name),
                    path = tostring(propData.path),
                    detail = tostring(lightOrErr)
                })
                completeOne("failed")
            end
            return
        end

        if isVehicle then
            logger:warn("[AMMImport] Skipped " .. propData.name .. " as it is a vehicle, must be spawned via Entity Record.")
            recordImportIssue(report, "vehicle_skipped", {
                fileName = fileName,
                propName = tostring(propData.name),
                path = tostring(propData.path)
            })
            completeOne("skipped")
            return
        end

        if not Game.GetResourceDepot():ResourceExists(propData.path) then
            logger:warn("[AMMImport] Resource for " .. propData.path .. " does not exist, skipping...")
            recordImportIssue(report, "resource_missing", {
                fileName = fileName,
                propName = tostring(propData.name),
                path = tostring(propData.path)
            })
            completeOne("skipped")
            return
        end

        inFlight = inFlight + 1
        local spawnable = require("modules/classes/spawn/entity/entityTemplate"):new()
        local completed = false

        local function completeAsync(outcome)
            if completed then return end
            completed = true

            local despawned, despawnErr = pcall(function ()
                if spawnable and spawnable.entityID then
                    Game.GetStaticEntitySystem():DespawnEntity(spawnable.entityID)
                end
            end)
            if not despawned then
                logger:warn("[AMMImport] Failed despawning temp entity: " .. tostring(despawnErr))
                recordImportIssue(report, "temp_entity_despawn_failed", {
                    fileName = fileName,
                    propName = tostring(propData.name),
                    path = tostring(propData.path),
                    detail = tostring(despawnErr)
                })
            end

            inFlight = math.max(0, inFlight - 1)
            completeOne(outcome)
            finalizeIfDone()
        end

        local loaded, loadErr = pcall(function ()
            spawnable:loadSpawnData({
                spawnData = propData.path,
                app = propData.app
            }, propData.pos, propData.rot)
        end)
        if not loaded then
            hadErrors = true
            logger:warn("[AMMImport] Failed loading spawn data for \"" .. tostring(propData.name) .. "\": " .. tostring(loadErr))
            recordImportIssue(report, "spawn_data_load_failed", {
                fileName = fileName,
                propName = tostring(propData.name),
                path = tostring(propData.path),
                detail = tostring(loadErr)
            })
            completeAsync("failed")
            return
        end

        spawnable:onBBoxLoaded(function (entity)
            if isCancelled() then
                cancelled = true
                completeAsync("skipped")
                return
            end

            local canConvert = amm.canConvertToMesh(spawnable, entity)
            local propImported = false

            local imported, importErr = pcall(function ()
                if isLight then
                    setInstanceDataLight(entity, isLight, spawnable)

                    if not isScaled then
                        o.spawnable = spawnable
                        o.name = o.spawnable:generateName(propData.name .. "_light")
                        o:setParent(lightCustom)
                    end

                    spawnable:loadInstanceData(entity, true)
                    -- logger:info("[AMMImport] Imported prop " .. propData.name .. " by generating instanceData for " .. utils.tableLength(spawnable.instanceDataChanges) .. " light components.")
                end
                if isScaled and not canConvert then
                    setInstanceDataMesh(entity, propData, spawnable)

                    o.spawnable = spawnable
                    o.name = o.spawnable:generateName(propData.name)
                    o:setParent(scaledProps)

                    o.spawnable:loadInstanceData(entity, true)
                    -- logger:info("[AMMImport] Imported prop " .. propData.name .. " by generating instanceData for " .. utils.tableLength(spawnable.instanceDataChanges) .. " mesh components.")
                end
                if canConvert then
                    local scale = spawnable.meshes[1].originalScale
                    scale.x = scale.x * propData.scale.x / 100
                    scale.y = scale.y * propData.scale.y / 100
                    scale.z = scale.z * propData.scale.z / 100

                    local mesh = require("modules/classes/spawn/mesh/mesh"):new()
                    mesh:loadSpawnData({
                        spawnData = spawnable.meshes[1].path,
                        app = spawnable.meshes[1].app,
                        scale = { x = scale.x, y = scale.y, z = scale.z }
                    }, spawnable.meshes[1].globalPosition, spawnable.meshes[1].globalRotation)

                    o.spawnable = mesh
                    o.name = o.spawnable:generateName(propData.name)
                    o:setParent(meshes)
                    -- logger:info("[AMMImport] Imported prop " .. propData.name .. " by converting to mesh node.")
                elseif not isLight and not isScaled then
                    o.spawnable = convertProp(propData)
                    o.name = o.spawnable:generateName(propData.name)
                    o:setParent(props)
                    -- logger:info("[AMMImport] Imported prop " .. propData.name .. " by converting to entity node.")
                end
                propImported = true
            end)

            if not imported then
                hadErrors = true
                logger:warn("[AMMImport] Failed importing prop \"" .. tostring(propData.name) .. "\": " .. tostring(importErr))
                recordImportIssue(report, "prop_import_failed", {
                    fileName = fileName,
                    propName = tostring(propData.name),
                    path = tostring(propData.path),
                    detail = tostring(importErr)
                })
                completeAsync("failed")
                return
            end

            completeAsync(propImported and "imported" or "failed")
        end)

        local spawned, spawnErr = pcall(function ()
            spawnable:spawn()
        end)
        if not spawned then
            hadErrors = true
            logger:warn("[AMMImport] Failed spawning temp entity for \"" .. tostring(propData.name) .. "\": " .. tostring(spawnErr))
            recordImportIssue(report, "temp_entity_spawn_failed", {
                fileName = fileName,
                propName = tostring(propData.name),
                path = tostring(propData.path),
                detail = tostring(spawnErr)
            })
            completeAsync("failed")
        end
    end

    timer = Cron.OnUpdate(function (tickTimer)
        if finished then
            tickTimer:Halt()
            return
        end

        if isCancelled() then
            cancelled = true
        end

        local dispatched = 0
        local startedAt = nowMs()

        while not cancelled
            and nextIndex <= total
            and inFlight < maxInFlight
            and dispatched < chunkQuantity do
            local prop = dataProps[nextIndex]
            nextIndex = nextIndex + 1
            dispatched = dispatched + 1

            dispatchProp(prop)

            if (nowMs() - startedAt) >= timeBudgetMs then
                break
            end
        end

        finalizeIfDone()
    end)

    finalizeIfDone()
end

function amm.importPreset(data, spawnedUI, importTasks)
    amm.importSinglePreset(data, spawnedUI, {
        chunkQuantity = 20,
        timeBudgetMs = 2.5,
        maxInFlight = 2,
        onProgress = function (count)
            amm.progress = amm.progress + (count or 0)
        end,
        onFinished = function ()
            importTasks:taskCompleted()
        end
    })
end

function amm.importPresets(savedUI)
    local importTasks = require("modules/utils/pipeline/tasks"):new()
    amm.progress = 0
    amm.total = 0

    for _, file in pairs(dir("data/AMMImport")) do
        if file.name:match("^.+(%..+)$") == ".json" then
            importTasks:addTask(function ()
                local data = config.loadFile("data/AMMImport/" .. file.name)
                data.file_name = data.file_name or file.name

                if type(data.props) ~= "table" then
                    logger:info("[AMMImport] Skipped \"" .. file.name .. "\" because it is not an AMM preset export.")
                    importTasks:taskCompleted()
                    return
                end

                amm.total = amm.total + #data.props
                amm.importSinglePreset(data, savedUI, {
                    chunkQuantity = 20,
                    timeBudgetMs = 2.5,
                    maxInFlight = 2,
                    onProgress = function (count)
                        amm.progress = amm.progress + (count or 0)
                    end,
                    onFinished = function ()
                        importTasks:taskCompleted()
                    end
                })
            end)
        end
    end

    importTasks:onFinalize(function ()
        logger:info("[AMMImport] All presets imported.")
        amm.importing = false
    end)

    amm.importing = true
    importTasks:run(true)
end

return amm
