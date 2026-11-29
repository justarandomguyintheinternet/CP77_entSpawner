local Cron = require("modules/utils/vendor/Cron")
local logger = require("modules/utils/core/logger")
local utils = require("modules/utils/core/utils")
local poses = require("modules/utils/data/poses")

---Plays one animset clip on a spawned NPC record through a pool of preview workspots that the
---WorldBuilderTools plugin retargets (`WBSetWorkspotAnimation`). A slot is only rewritten once its
---actor has left and its device is gone.
local posePreview = {}

local DEVICE_TEMPLATE = "base\\spawner\\workspot_device.ent"
local SLOT_PATH = "base\\spawner\\poses\\preview_%02d.workspot"
local SLOT_COUNT = 40
local POLL_SECONDS = 0.05
local LOAD_TIMEOUT = 5
local EXIT_TIMEOUT = 2
local ENTRY_TIMEOUT = 1
local POSE_MAX_MS = 100
local MAX_ENTRY_TRIES = 3
local REPLAY_DELAY = 0.4

---@class PoseRequest
---@field animset PoseAnimset
---@field clip PoseClip
---@field rigKey string Rig hash key the animset was listed under.
---@field loop boolean

---@class PoseSession
---@field request PoseRequest
---@field slot table?
---@field deviceID entEntityID?
---@field phase string `loading`, `spawning`, `playing`, `stopping`
---@field serial integer
---@field timer any?

local slots = {}
for index = 1, SLOT_COUNT do
    slots[index] = { path = SLOT_PATH:format(index - 1), token = nil, owner = nil, releasedAt = -math.huge, acquiredAt = 0 }
end

---@type table<table, PoseSession>
local sessions = setmetatable({}, { __mode = "k" })
---@type table<table, PoseRequest> Requests waiting for their record to settle after a move or respawn.
local pending = setmetatable({}, { __mode = "k" })
local replayTimers = setmetatable({}, { __mode = "k" })
local teleporting = setmetatable({}, { __mode = "k" })
local serialCounter = 0

---@return boolean
function posePreview.isAvailable()
    local ok, ready = pcall(function ()
        return WBWorkspotToolsReady ~= nil and WBWorkspotToolsReady()
    end)
    return ok and ready == true
end

---@param record table
---@return gamePuppet?
local function getNPC(record)
    local entity = record:getEntity()
    if entity and entity:IsA("NPCPuppet") then
        return entity
    end
end

---@param session PoseSession
local function haltTimer(session)
    if session.timer then
        Cron.Halt(session.timer)
        session.timer = nil
    end
end

---Polls `condition` every tick until it holds or `timeout` elapses, then calls `done(success)`.
---@param session PoseSession
---@param timeout number
---@param condition fun(): boolean
---@param done fun(success: boolean)
local function waitFor(session, timeout, condition, done)
    haltTimer(session)
    local serial = session.serial
    local started = os.clock()

    session.timer = Cron.Every(POLL_SECONDS, function (timer)
        if session.serial ~= serial then
            timer:Halt()
            return
        end

        local ok, met = pcall(condition)
        if (ok and met) or os.clock() - started >= timeout then
            timer:Halt()
            session.timer = nil
            done(ok and met == true)
        end
    end)
end

---@return table? slot
local function acquireSlot()
    local now = os.clock()
    local best = nil
    for _, slot in ipairs(slots) do
        if not slot.owner and now - slot.releasedAt >= 0.25 and (not best or slot.releasedAt < best.releasedAt) then
            best = slot
        end
    end
    return best
end

---Record whose slot was taken first among the previews that can be stopped (not `except`).
---@param except table
---@return table? record
local function findEvictableRecord(except)
    local oldest = nil
    for _, slot in ipairs(slots) do
        local owner = slot.owner
        local session = owner and sessions[owner]
        if owner ~= except and session and session.slot == slot and session.phase ~= "stopping"
            and (not oldest or slot.acquiredAt < oldest.acquiredAt) then
            oldest = slot
        end
    end
    return oldest and oldest.owner
end

---@param slot table
---@return any? workWorkspotResource
local function getSlotResource(slot)
    if not slot.token then
        slot.token = Game.GetResourceDepot():LoadResource(slot.path)
    end
    if slot.token:IsFailed() then
        return nil
    end
    if slot.token:IsLoaded() then
        return slot.token:GetResource()
    end
end

---@param session PoseSession
local function despawnDevice(session)
    if session.deviceID then
        pcall(function () Game.GetDynamicEntitySystem():DeleteEntity(session.deviceID) end)
        session.deviceID = nil
    end
end

---@param session PoseSession
local function releaseSlot(session)
    if session.slot then
        session.slot.owner = nil
        session.slot.releasedAt = os.clock()
        session.slot = nil
    end
end

---Tears a session down: exits the actor, then frees its device and slot.
---@param record table
---@param onDone fun()?
local function stopSession(record, onDone)
    local session = sessions[record]
    if not session then
        if onDone then onDone() end
        return
    end

    serialCounter = serialCounter + 1
    session.serial = serialCounter
    session.phase = "stopping"

    local npc = getNPC(record)
    local workspotSystem = Game.GetWorkspotSystem()
    local inWorkspot = npc and workspotSystem:IsActorInWorkspot(npc)

    local function finish()
        despawnDevice(session)
        releaseSlot(session)
        if sessions[record] == session then
            sessions[record] = nil
        end
        if onDone then onDone() end
    end

    if not inWorkspot then
        finish()
        return
    end

    workspotSystem:SendFastExitSignal(npc, Vector3.new(0, 0, 0), false, false, true)
    waitFor(session, EXIT_TIMEOUT, function ()
        local current = getNPC(record)
        return not current or not workspotSystem:IsActorInWorkspot(current)
    end, function (exited)
        if not exited then
            -- The slot keeps its owner: rewriting it under an actor that is still inside crashes the game.
            logger:warn("[posePreview] Actor did not leave the preview workspot; slot kept reserved")
            session.slot = nil
        end
        finish()
    end)
end

---@param record table
---@param session PoseSession
---@param tries integer
local function enter(record, session, tries)
    local npc = getNPC(record)
    local device = session.deviceID and Game.GetDynamicEntitySystem():GetEntity(session.deviceID)
    if not npc or not device then
        stopSession(record)
        return
    end

    local packDevice = session.request.animset.device
    local componentName = packDevice and packDevice.comp or "workspot"
    local component = device:FindComponentByName(componentName)
    if not component then
        logger:error(string.format("[posePreview] %s has no %s component", packDevice and packDevice.ent or DEVICE_TEMPLATE, componentName))
        stopSession(record)
        return
    end

    local workspotSystem = Game.GetWorkspotSystem()
    if session.slot then
        component.workspotResource = ResRef.FromString(session.slot.path)
    end
    workspotSystem:PlayInDeviceSimple(device, npc, false, componentName, "", "", 0, gameWorkspotSlidingBehaviour.PlayAtResourcePosition)
    if packDevice then
        workspotSystem:SendJumpToAnimEnt(npc, session.request.clip.name, true)
    end
    session.phase = "playing"

    -- Entered once is enough: a clip played without Loop leaves the workspot when it ends.
    waitFor(session, ENTRY_TIMEOUT, function ()
        local current = getNPC(record)
        return current ~= nil and Game.GetWorkspotSystem():IsActorInWorkspot(current)
    end, function (entered)
        if not entered and tries < MAX_ENTRY_TRIES and sessions[record] == session then
            enter(record, session, tries + 1)
        elseif not entered then
            logger:warn("[posePreview] Actor did not enter the preview workspot: " .. session.request.clip.name)
        end
    end)
end

---@param record table
---@param session PoseSession
local function spawnDevice(record, session)
    session.phase = "spawning"

    local packDevice = session.request.animset.device
    local rotation = EulerAngles.new(record.rotation.roll, record.rotation.pitch, record.rotation.yaw)
    if packDevice then
        -- AMM spawns pose pack entities turned around the actor's yaw.
        rotation.yaw = rotation.yaw + 180
    end

    local spec = DynamicEntitySpec.new()
    spec.templatePath = packDevice and packDevice.ent or DEVICE_TEMPLATE
    spec.position = record.position
    spec.orientation = rotation:ToQuat()
    spec.alwaysSpawned = true
    session.deviceID = Game.GetDynamicEntitySystem():CreateEntity(spec)

    local componentName = packDevice and packDevice.comp or "workspot"
    local target = Vector4.new(record.position.x, record.position.y, record.position.z, 1)
    waitFor(session, LOAD_TIMEOUT, function ()
        local device = Game.GetDynamicEntitySystem():GetEntity(session.deviceID)
        -- Entering before the device stands at its spec position mirrors the actor through the world origin.
        return device ~= nil and device:FindComponentByName(componentName) ~= nil
            and Vector4.Distance(device:GetWorldPosition(), target) < 0.05
    end, function (ready)
        if not ready then
            logger:warn("[posePreview] Preview device did not attach")
            stopSession(record)
            return
        end
        enter(record, session, 1)
    end)
end

---@param record table
---@param session PoseSession
local function retarget(record, session)
    local request = session.request
    local resource = getSlotResource(session.slot)
    -- A single-frame pose played once ends on entry and leaves the workspot at once: always hold it.
    local loop = request.loop or (request.clip.ms or 0) < POSE_MAX_MS

    local ok, result = pcall(function ()
        return WBSetWorkspotAnimation(resource, request.animset.rig, request.animset.ref, CName.new(request.clip.name), loop)
    end)
    if not ok or not result then
        logger:error(string.format("[posePreview] Could not retarget %s to %s (%s)", session.slot.path, request.clip.name, tostring(result)))
        stopSession(record)
        return
    end

    spawnDevice(record, session)
end

---@param record table
---@param request PoseRequest
local function startSession(record, request)
    if request.animset.device then
        serialCounter = serialCounter + 1
        local session = { request = request, phase = "loading", serial = serialCounter }
        sessions[record] = session
        spawnDevice(record, session)
        return
    end

    serialCounter = serialCounter + 1
    local session = { request = request, phase = "loading", serial = serialCounter }
    sessions[record] = session

    local function begin(slot)
        session.slot = slot
        session.phase = "loading"
        slot.owner = record
        slot.acquiredAt = os.clock()

        -- The animset is loaded through the slot's own handle; this only waits for both to be resident.
        local animsetToken = Game.GetResourceDepot():LoadResource(request.animset.ref:match("^%d+$") and (request.animset.ref .. "ULL") or request.animset.ref)

        waitFor(session, LOAD_TIMEOUT, function ()
            return getSlotResource(slot) ~= nil and (animsetToken:IsLoaded() or animsetToken:IsFailed())
        end, function (loaded)
            if not loaded or animsetToken:IsFailed() then
                logger:warn("[posePreview] Could not load " .. request.animset.path)
                stopSession(record)
                return
            end
            retarget(record, session)
        end)
    end

    local function giveUp(message)
        if sessions[record] == session then
            sessions[record] = nil
        end
        if record.poseRequest == request then
            record.poseRequest = nil
        end
        ImGui.ShowToast(ImGui.Toast.new(ImGui.ToastType.Error, 4000, message))
    end

    local slot = acquireSlot()
    if slot then
        begin(slot)
        return
    end

    -- Pool full: the oldest preview gives its slot up.
    local evicted = findEvictableRecord(record)
    if not evicted then
        giveUp(string.format("All %d animation slots are reserved: reload the mods to free them", SLOT_COUNT))
        return
    end

    local name = evicted.object and evicted.object.name or "another NPC"
    ImGui.ShowToast(ImGui.Toast.new(ImGui.ToastType.Warning, 3500,
        string.format("All %d animation slots are in use: stopped the preview on %s", SLOT_COUNT, name)))
    posePreview.stop(evicted)

    session.phase = "waiting"
    waitFor(session, EXIT_TIMEOUT + 1, function ()
        return acquireSlot() ~= nil
    end, function ()
        local freed = acquireSlot()
        if freed then
            begin(freed)
        else
            giveUp("No animation slot came free")
        end
    end)
end

---Plays `request` on the record's NPC, replacing whatever it was previewing.
---@param record table
---@param request PoseRequest
function posePreview.play(record, request)
    if not getNPC(record) then return end
    if not request.animset.device and not posePreview.isAvailable() then
        ImGui.ShowToast(ImGui.Toast.new(ImGui.ToastType.Warning, 3000, "Playing this animation requires the World Builder Tools plugin"))
        return
    end

    pending[record] = nil
    record.poseRequest = request

    stopSession(record, function ()
        if record.poseRequest == request and getNPC(record) then
            startSession(record, request)
        end
    end)
end

---@param record table
---@param keepRequest boolean? Keep the clip so it resumes after a respawn.
function posePreview.stop(record, keepRequest)
    pending[record] = nil
    if not keepRequest then
        record.poseRequest = nil
    end
    stopSession(record)
end

---@param record table
---@return PoseRequest?
function posePreview.getRequest(record)
    return record.poseRequest
end

---@return integer used Slots held by a preview, or reserved after an actor failed to leave.
---@return integer total
function posePreview.getSlotUsage()
    local used = 0
    for _, slot in ipairs(slots) do
        if slot.owner then
            used = used + 1
        end
    end
    return used, SLOT_COUNT
end

---@param record table
---@return string? phase
function posePreview.getPhase(record)
    local session = sessions[record]
    return session and session.phase or (pending[record] and "waiting") or nil
end

---Lets a record move while previewing: exits the workspot (teleports are dropped inside one),
---runs `teleport` and replays once the record stops moving.
---@param record table
---@param teleport fun()
---@return boolean handled True when the move was taken over.
function posePreview.handleMove(record, teleport)
    local request = record.poseRequest
    if not request or teleporting[record] then return false end

    local function scheduleReplay()
        teleporting[record] = true
        pcall(teleport)
        teleporting[record] = nil
        if replayTimers[record] then
            Cron.Halt(replayTimers[record])
        end
        pending[record] = request
        replayTimers[record] = Cron.After(REPLAY_DELAY, function ()
            replayTimers[record] = nil
            if pending[record] == request and record.poseRequest == request then
                posePreview.play(record, request)
            end
        end)
    end

    local session = sessions[record]
    if session then
        if session.phase ~= "stopping" then
            stopSession(record, scheduleReplay)
        end
        return true
    end

    scheduleReplay()
    return true
end

---Resumes the record's clip once its NPC is back after a respawn.
---@param record table
function posePreview.onAttached(record)
    local request = record.poseRequest
    local npc = getNPC(record)
    if not request or not npc then return end

    if utils.indexValue(poses.getEntityRigs(npc), request.rigKey) == -1 then
        record.poseRequest = nil
        return
    end

    if not sessions[record] then
        Cron.After(REPLAY_DELAY, function ()
            if record.poseRequest == request and not sessions[record] then
                posePreview.play(record, request)
            end
        end)
    end
end

return posePreview
