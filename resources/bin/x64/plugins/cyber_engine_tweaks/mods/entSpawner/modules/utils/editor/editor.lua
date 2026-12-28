local utils = require("modules/utils/core/utils")
local input = require("modules/utils/core/input")
local intersection = require("modules/utils/editor/intersection")
local settings = require("modules/utils/core/settings")
local visualizer = require("modules/utils/preview/visualizer")
local history = require("modules/utils/project/history")
local style = require("modules/ui/style")
local projectedWireframe = require("modules/utils/editor/projectedWireframe")
local brushTool = require("modules/utils/editor/brush")
local elevatorDoors = require("modules/utils/data/elevatorDoors")
local soundSystemData = require("modules/utils/data/soundSystem")
local gameUtils = require("modules/utils/game/gameUtils")
local Cron = require("modules/utils/vendor/Cron")

-- Squared distance from which a teleport shows a loading screen: game default (64 m), and never.
local LOADING_SCREEN_DISTANCE_DEFAULT = 4096
local LOADING_SCREEN_DISTANCE_OFF = 2147483648
-- Wait after leaving, in seconds then in frames so that one long frame cannot use it all up.
local LOADING_SCREEN_RESTORE_DELAY = 1
local LOADING_SCREEN_RESTORE_FRAMES = 30
local loadingScreenTimer = nil

---@class editor
---@field active boolean
---@field camera camera?
---@field baseUI baseUI?
---@field spawnedUI spawnedUI?
---@field spawnUI spawnUI?
---@field suspendState boolean
---@field hoveredArrow string
---@field hoveredRing string Rotation ring under the cursor: "x", "y", "z" or "none"
---@field ringDrag boolean A rotation ring is being dragged
---@field ringWedge table? Plane and colour of the angle wedge drawn while a ring is dragged
---@field frame integer Counts editor draws
---@field cancelledFrame integer? The `frame` in which a transform was last cancelled
---@field ringGrabPoint Vector4? World point of the hovered ring nearest the cursor, where a ring drag starts
---@field rotationDragSign number Flips a keyboard rotation so it follows the cursor when its axis points away from the camera
---@field rotationLastAngle number? Cursor angle of the rotation in progress on the previous frame
---@field rotationSwept number Degrees the rotation in progress has turned, unwrapped past 180
---@field currentAxis string
---@field originalDiff table?
---@field grab boolean
---@field rotate boolean
---@field scale boolean
---@field dragging boolean
---@field originalPosition Vector4?
---@field originalRotation EulerAngles?
---@field originalScale Vector4?
---@field originalRotationQuat Quaternion?
---@field rotationAxisWorld Vector4?
---@field interface gamestateMachineGameScriptInterface?
---@field depthSelectElements table
---@field depthSelectOpen boolean
---@field depthElementsMaxWidth number
---@field boxSelectActive boolean
---@field boxSelectStart table
---@field freeflyWasActive boolean
local editor = {
    active = false,
    camera = nil,
    baseUI = nil,
    spawnedUI = nil,
    spawnUI = nil,
    suspendState = false,
    hoveredArrow = "none",
    hoveredRing = "none",
    ringDrag = false,
    ringGrabPoint = nil,
    rotationDragSign = 1,
    rotationLastAngle = nil,
    rotationSwept = 0,
    frame = 0,
    cancelledFrame = nil,
    ringWedge = nil,
    currentAxis = "none",
    originalDiff = {pos = nil, rot = nil, scale = nil},
    dragging = false,
    grab = false,
    rotate = false,
    scale = false,
    originalPosition = nil,
    originalRotation = nil,
    originalScale = nil,
    originalRotationQuat = nil,
    rotationAxisWorld = nil,
    interface = nil,
    depthSelectElements = {},
    depthSelectOpen = false,
    depthElementsMaxWidth = 0,
    boxSelectActive = false,
    boxSelectStart = { x = 0, y = 0 },
    ---Set by a spawnable's viewport overlay while the cursor is on one of its handles (`hovered`) or
    ---drags one (`dragging`); selection, gizmo and box select then leave the mouse to it.
    handleCapture = { hovered = false, dragging = false },
    wireframeCacheEpoch = -1,
    wireframeLeafCache = {},
    wireframeBoundsCache = {},
    wireframeMultiLeafCache = nil,

    freeflyWasActive = false,
    brush = {
        active = false,
        sourceGroup = nil,
        sourceGroupId = nil,
        radius = 10,
        strokeCooldown = 0,
        randomizeRotX = false,
        randomizeRotY = false,
        randomizeRotZ = false,
        hiddenPaint = false,
        hiddenDotColor = { 0.0, 0.6, 1.0 },
        scaleVariation = 0,
        rngState = nil
    }
}

---@return boolean
local function selectedVisualizersEnabled()
    return settings.selectedVisualizersEnabled ~= false
end

brushTool.attach(editor)

---@return boolean
local function isSpawnedNameEditActive()
    return editor.spawnedUI
        and type(editor.spawnedUI.isNameEditActive) == "function"
        and editor.spawnedUI.isNameEditActive()
end

---Returns whether the active editor viewport has keyboard focus.
---@return boolean focused
function viewportFocused()
    return editor.active and input.context.viewport.focused and not isSpawnedNameEditActive()
end

---Returns whether the active editor viewport is hovered.
---@return boolean hovered
function viewportHovered()
    return editor.active and input.context.viewport.hovered and not isSpawnedNameEditActive()
end

---Whether an element panel is waiting for a pick.
---@return boolean armed
local function isHierarchyPickArmed()
    return editor.spawnedUI ~= nil
        and type(editor.spawnedUI.isHierarchyPickActive) == "function"
        and editor.spawnedUI.isHierarchyPickActive() == true
        and not isSpawnedNameEditActive()
end

local function getActiveCameraSystem()
    local ok, cameraSystem = pcall(function ()
        return Game.GetCameraSystem()
    end)

    return ok and cameraSystem or nil
end

local function getActiveCameraWorldTransform()
    local cameraSystem = getActiveCameraSystem()
    if not cameraSystem or not Transform or not Transform.new then
        return nil
    end

    local transform = Transform.new()
    local ok, hasTransform = pcall(function ()
        return cameraSystem:GetActiveCameraWorldTransform(transform)
    end)

    if ok and hasTransform then
        return transform
    end

    return nil
end

local function getFPPCameraLocalToWorld()
    local player = GetPlayer()
    if not player then return nil end

    local camera = player:GetFPPCameraComponent()
    if not camera then return nil end

    return camera:GetLocalToWorld()
end

---Returns whether the active camera follows the player.
---@return boolean
function editor.isCameraAttachedToPlayer()
    if editor.active then
        return false
    end

    local xUtilsMod = GetMod("XUtils")
    if xUtilsMod and xUtilsMod.CameraController and xUtilsMod.CameraController.isActive() then
        return false
    end

    local freefly = GetMod("freefly")
    if freefly and freefly.runtimeData.active then
        return false
    end

    local player = Game.GetPlayer()
    if not player then
        return true
    end

    local fpp = player:GetFPPCameraComponent()
    if not fpp or not fpp.IsActive then
        return true
    end

    local ok, active = pcall(function ()
        return fpp:IsActive()
    end)

    if ok and active ~= nil then
        return active == true
    end

    return true
end

local function getTransformPosition(transform)
    if not transform then return nil end

    if transform.GetTranslation then
        local ok, position = pcall(function () return transform:GetTranslation() end)
        if ok and position then return position end
    end

    if transform.GetPosition then
        local ok, position = pcall(function () return transform:GetPosition() end)
        if ok and position then return position end
    end

    return transform.position or transform.Position
end

local function getTransformRotation(transform)
    if not transform then return nil end

    if transform.GetRotation then
        local ok, rotation = pcall(function () return transform:GetRotation() end)
        if ok and rotation then return rotation end
    end

    local orientation = transform.orientation or transform.Orientation
    if orientation and orientation.ToEulerAngles then
        local ok, rotation = pcall(function () return orientation:ToEulerAngles() end)
        if ok and rotation then return rotation end
    end

    if transform.GetOrientation then
        local ok, rotation = pcall(function ()
            local orientationValue = transform:GetOrientation()
            return orientationValue and orientationValue:ToEulerAngles() or nil
        end)
        if ok and rotation then return rotation end
    end

    return nil
end

local function getTransformForward(transform)
    if not transform then return nil end

    if transform.GetAxisY then
        local ok, forward = pcall(function () return transform:GetAxisY() end)
        if ok and forward then return forward end
    end

    local orientation = transform.orientation or transform.Orientation
    if orientation and orientation.GetForward then
        local ok, forward = pcall(function () return orientation:GetForward() end)
        if ok and forward then return forward end
    end

    if Transform and Transform.GetForward then
        local ok, forward = pcall(function () return Transform.GetForward(transform) end)
        if ok and forward then return forward end
    end

    local rotation = getTransformRotation(transform)
    if rotation and rotation.GetForward then
        local ok, forward = pcall(function () return rotation:GetForward() end)
        if ok and forward then return forward end
    end

    return nil
end

---Returns the FPP camera transform.
---@return any? transform
function editor.getCameraLocalToWorld()
    return getFPPCameraLocalToWorld()
end

---Returns the active camera position.
---@return Vector4? position
function editor.getCameraPosition()
    return getTransformPosition(getActiveCameraWorldTransform())
        or getTransformPosition(getFPPCameraLocalToWorld())
end

---Returns the active camera rotation.
---@return EulerAngles? rotation
function editor.getCameraRotation()
    local rotation = getTransformRotation(getActiveCameraWorldTransform())
        or getTransformRotation(getFPPCameraLocalToWorld())

    if rotation then
        return rotation
    end

    local forward = editor.getCameraForward()
    return forward and forward:ToRotation() or nil
end

---Returns a camera-facing rotation for hover previews.
---@return EulerAngles? facing
function editor.getCameraFacingRotation()
    local cameraRotation = editor.getCameraRotation()
    if not cameraRotation then
        return nil
    end

    local facing = EulerAngles.new(cameraRotation)
    facing.yaw = facing.yaw - 180
    facing.pitch = -facing.pitch
    return facing
end

---Returns the active camera's forward vector.
---@return Vector4? forward
function editor.getCameraForward()
    local cameraSystem = getActiveCameraSystem()
    if cameraSystem and cameraSystem.GetActiveCameraForward then
        local ok, forward = pcall(function ()
            return cameraSystem:GetActiveCameraForward()
        end)
        if ok and forward then return forward end
    end

    return getTransformForward(getActiveCameraWorldTransform())
        or getTransformForward(getFPPCameraLocalToWorld())
end

---Returns the active camera FOV.
---@return number? fov
function editor.getCameraFOV()
    local cameraSystem = getActiveCameraSystem()
    if cameraSystem and cameraSystem.GetActiveCameraFOV then
        local ok, fov = pcall(function ()
            return cameraSystem:GetActiveCameraFOV()
        end)
        if ok and fov then return fov end
    end

    local player = GetPlayer()
    local camera = player and player:GetFPPCameraComponent() or nil
    return camera and camera:GetFOV() or nil
end

---Returns whether teleporting should move the editor camera instead of the player.
---@return boolean
function editor.isCameraTeleportTarget()
    return editor.camera ~= nil and editor.camera.active == true
end

---Teleports the detached editor camera or the player.
---@param position Vector4 Target world position.
---@param rotationLike any? Optional target rotation; the current one is kept when omitted.
---@param opts table? Forwarded to `gameUtils.teleportPlayer` on the player path.
---@param cameraDistance number? Optional editor camera boom distance, see `camera.teleportTo`.
---@return boolean teleported
function editor.teleportToPosition(position, rotationLike, opts, cameraDistance)
    if not position then return false end

    if editor.isCameraTeleportTarget() then
        return editor.camera.teleportTo(position, rotationLike, cameraDistance)
    end

    gameUtils.teleportPlayer(position, rotationLike, opts)
    return true
end

---Whether a transform is running, or was cancelled this frame. Esc and right-click, which cancel
---one, use this to do nothing else.
---@return boolean
function editor.isTransforming()
    return editor.grab or editor.rotate or editor.scale or editor.currentAxis ~= "none"
        or editor.cancelledFrame == editor.frame
end

---Ends active group-rotation drag state when the current selection is a group.
local function clearGroupRotationDragState()
    local selected = editor.getSelected()
    if selected and selected.endRotationDrag and utils.isA(selected, "positionableGroup") then
        selected:endRotationDrag()
    end
end

---Cancels the transform and restores its original values.
function editor.cancleEditingTransform()
    if editor.grab or editor.rotate or editor.scale or editor.currentAxis ~= "none" then
        editor.cancelledFrame = editor.frame
    end

    editor.grab = false
    editor.rotate = false
    editor.scale = false
    editor.ringDrag = false

    local element = editor.getSelected()
    if not element or editor.currentAxis == "none" then return end
    editor.currentAxis = "none"
    -- Rotation first: rotating a group moves its centre.
    element:setRotation(editor.originalRotation)
    element:setPosition(editor.originalPosition)
    element:setScale(editor.originalScale, true)
    if element.spawnable and element.spawnable.onEditorMoveCancel then
        element.spawnable:onEditorMoveCancel()
    end

    editor.originalDiff.pos = nil
    editor.originalDiff.rot = nil
    editor.originalDiff.scale = nil
    editor.originalRotationQuat = nil
    editor.rotationAxisWorld = nil
    clearGroupRotationDragState()
    input.trackNumeric(false)
end

---Confirms current interaction by recording edits or selecting under cursor when idle.
---@return boolean handled
local function tryResolveHierarchyPickFromWorld()
    if not editor.spawnedUI
        or type(editor.spawnedUI.isHierarchyPickActive) ~= "function"
        or type(editor.spawnedUI.resolveHierarchyPick) ~= "function"
        or not editor.spawnedUI.isHierarchyPickActive() then
        return false
    end

    local player = GetPlayer()
    if not player then
        return false
    end

    local excludeIds = nil
    local request = editor.spawnedUI.hierarchyPickRequest
    if request and request.ownerId then
        excludeIds = { [request.ownerId] = true }
    end

    -- Prevent repeated picks from hitting newly spawned geometry.
    if request and type(request.getWorldExcludeIds) == "function" then
        local ok, extra = pcall(request.getWorldExcludeIds)

        if ok and type(extra) == "table" then
            excludeIds = excludeIds or {}

            for id in pairs(extra) do
                excludeIds[id] = true
            end
        end
    end

    local ray = editor.getScreenToWorldRay()
    local origin = player:GetFPPCameraComponent():GetLocalToWorld():GetTranslation()
    local hit = editor.getRaySceneIntersection(ray, origin, excludeIds, true)
    if not hit.hit or not hit.result or not hit.result.position then
        return false
    end

    local hitPosition = hit.result.position
    local worldPickTarget = {
        getPosition = function()
            return hitPosition
        end
    }

    return editor.spawnedUI.resolveHierarchyPick(worldPickTarget)
end

function editor.confirmEditingTransform()
    if editor.isBrushActive and editor.isBrushActive() then
        return
    end

    local handleCaptured = editor.handleCapture.hovered or editor.handleCapture.dragging
    if not editor.grab and not editor.rotate and not editor.scale and editor.hoveredArrow == "none" and editor.hoveredRing == "none" and not editor.spawnUI.popupSpawnHit and not handleCaptured then
        local hierarchyPickActive = editor.spawnedUI
            and type(editor.spawnedUI.isHierarchyPickActive) == "function"
            and editor.spawnedUI.isHierarchyPickActive()

        if hierarchyPickActive then
            tryResolveHierarchyPickFromWorld()
        else
            editor.setTarget()
        end
    end

    if editor.grab or editor.rotate or editor.scale then
        editor.recordChange()
    end

    editor.grab = false
    editor.rotate = false
    editor.scale = false
    editor.currentAxis = "none"
    editor.originalRotationQuat = nil
    editor.rotationAxisWorld = nil
    clearGroupRotationDragState()
    input.trackNumeric(false)
end

---Initializes editor dependencies and input bindings.
---@param spawner spawner Main spawner runtime instance used to resolve UI modules.
function editor.init(spawner)
    editor.baseUI = spawner.baseUI
    editor.spawnedUI = spawner.baseUI.spawnedUI
    editor.spawnUI = spawner.baseUI.spawnUI

    editor.camera = require("modules/utils/editor/camera")

    input.registerMouseAction(ImGuiMouseButton.Right, function()
        editor.cancleEditingTransform()
    end, viewportHovered)
    input.registerMouseAction(ImGuiMouseButton.Left, function ()
        editor.confirmEditingTransform()
    end,
    function ()
        return viewportHovered()
    end)

    input.registerImGuiHotkey({ ImGuiKey.Escape }, function()
        if editor.spawnedUI
            and type(editor.spawnedUI.isHierarchyPickActive) == "function"
            and editor.spawnedUI.isHierarchyPickActive()
            and type(editor.spawnedUI.cancelHierarchyPick) == "function" then
            editor.spawnedUI.cancelHierarchyPick()
            return
        end
        editor.cancleEditingTransform()
    end, viewportHovered)

    -- Allow panel-armed picks while editor mode is off.
    input.registerMouseAction(ImGuiMouseButton.Left, function()
        tryResolveHierarchyPickFromWorld()
    end, function()
        return not editor.active and isHierarchyPickArmed() and input.context.viewport.hovered
    end)

    input.registerImGuiHotkey({ ImGuiKey.Escape }, function()
        editor.spawnedUI.cancelHierarchyPick()
    end, function()
        return not editor.active and isHierarchyPickArmed()
    end)
    input.registerImGuiHotkey({ ImGuiKey.Enter }, function ()
        editor.confirmEditingTransform()
    end,
    function ()
        return viewportHovered()
    end)

    input.registerImGuiHotkey({ ImGuiKey.Tab }, editor.centerCamera, function ()
        return not isSpawnedNameEditActive() and editor.active and (input.context.viewport.focused or input.context.hierarchy.focused)
    end)

    -- With separate gizmos, G and R also switch the gizmo shown; with Shift they only switch it.
    input.registerImGuiHotkey({ ImGuiKey.G }, function ()
        if settings.gizmoRingMode == "split" then
            editor.setGizmoMode("move")
            if ImGui.IsKeyDown(ImGuiKey.LeftShift) or ImGui.IsKeyDown(ImGuiKey.RightShift) then return end
        end
        editor.toggleTransform("translate")
    end, viewportHovered)

    input.registerImGuiHotkey({ ImGuiKey.R }, function ()
        if ImGui.IsKeyDown(ImGuiKey.LeftCtrl) then
            return
        end
        if settings.gizmoRingMode == "split" then
            editor.setGizmoMode("rotate")
            if ImGui.IsKeyDown(ImGuiKey.LeftShift) or ImGui.IsKeyDown(ImGuiKey.RightShift) then return end
        end
        editor.toggleTransform("rotate")
    end, viewportHovered)

    input.registerImGuiHotkey({ ImGuiKey.S }, function ()
        editor.toggleTransform("scale")
    end, viewportHovered)

    input.registerImGuiHotkey({ ImGuiKey.X }, function ()
        if not (editor.grab or editor.rotate or editor.scale) then return end

        if ImGui.IsKeyDown(ImGuiKey.LeftShift) and not editor.rotate then
            editor.currentAxis = "yz"
        else
            editor.currentAxis = "x"
        end
        editor.updateArrowColor()
        editor.updateCurrentAxis()
    end, viewportHovered)

    input.registerImGuiHotkey({ ImGuiKey.Y }, function ()
        if not (editor.grab or editor.rotate or editor.scale) then return end

        if ImGui.IsKeyDown(ImGuiKey.LeftShift) and not editor.rotate then
            editor.currentAxis = "xz"
        else
            editor.currentAxis = "y"
        end
        editor.updateArrowColor()
        editor.updateCurrentAxis()
    end, viewportHovered)

    input.registerImGuiHotkey({ ImGuiKey.Z }, function ()
        if not (editor.grab or editor.rotate or editor.scale) then return end

        if ImGui.IsKeyDown(ImGuiKey.LeftShift) and not editor.rotate then
            editor.currentAxis = "xy"
        else
            editor.currentAxis = "z"
        end
        editor.updateArrowColor()
        editor.updateCurrentAxis()
    end, viewportHovered)

    input.registerImGuiHotkey({ ImGuiKey.LeftShift, ImGuiKey.D }, function ()
        local ray = editor.getScreenToWorldRay()
        local hit = editor.getRaySceneIntersection(ray, GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation(), nil, false)

        if #hit.allHits == 0 then
            editor.depthSelectOpen = false
            return
        end

        editor.depthSelectOpen = true
        editor.depthSelectElements = hit.allHits
        table.sort(editor.depthSelectElements, function (a, b)
            return a.distance < b.distance
        end)

        local max = 0
        for _, hit in pairs(editor.depthSelectElements) do
            local x, _ = ImGui.CalcTextSize(string.format("[%.2f m]", hit.distance))
            max = math.max(max, x)
        end

        editor.depthElementsMaxWidth = max
    end, viewportHovered)

    input.registerImGuiHotkey({ ImGuiKey.A, ImGuiKey.LeftShift }, function ()
        editor.baseUI.spawnUI.openPopup = true
    end, viewportHovered)

    input.registerImGuiHotkey({ ImGuiKey.LeftCtrl, ImGuiKey.R }, function ()
        editor.baseUI.spawnUI.repeatLastSpawn()
    end, viewportHovered)

    Observe("LocomotionEventsTransition", "OnUpdate", function(_, _, _, interface)
        editor.interface = interface
    end)
end

---Returns the selected positionable or multi-select proxy.
---@return positionable? selected
function editor.getSelected()
    editor.spawnedUI.ensureCache()

    if #editor.spawnedUI.selectedPaths == 0 then return end

    if #editor.spawnedUI.selectedPaths == 1 then
        if editor.spawnedUI.selectedPaths[1].ref:isLocked() then
            return
        end
        local ref = editor.spawnedUI.selectedPaths[1].ref
        if utils.isA(ref, "positionable") then
            -- An entity can hand the gizmo to one of its components.
            local focused = ref.spawnable and ref.spawnable.getFocusedComponentTransform and ref.spawnable:getFocusedComponentTransform()
            return focused or ref
        end
    else
        return editor.spawnedUI.getMultiSelectGroup()
    end
end

---Centers the editor camera on the current selection.
function editor.centerCamera()
    if not editor.spawnedUI.selectedPaths[1] and editor.active then return end

    local singleTarget = editor.spawnedUI.selectedPaths[1].ref

    local pos = Vector4.new(singleTarget:getPosition())
    if utils.isA(singleTarget, "spawnableElement") then
        pos = Vector4.new(singleTarget.spawnable:getCenter())
    end

    if utils.distanceVector(pos, singleTarget:getPosition()) > 25 then
        pos = Vector4.new(singleTarget:getPosition())
    end

    local distance
    if #editor.spawnedUI.selectedPaths > 1 then
        pos = Vector4.new(editor.spawnedUI.getMultiSelectGroup():getPosition())
        distance = editor.camera.distance
    elseif utils.isA(singleTarget, "spawnableElement") then -- Single spawnableElement
        local size = singleTarget.spawnable:getSize()
        distance = math.min(10, math.max(size.x, size.y, size.z, 1) * 2)
    else -- Single positionableGroup
        distance = editor.camera.distance
    end

    pos.z = pos.z - 1.5
    editor.camera.transition(editor.camera.cameraTransform.position, pos, editor.camera.cameraTransform.rotation, editor.camera.cameraTransform.rotation, distance, 0.5)
end

---Removes highlights from selected or all spawned entries.
---@param onlySelected boolean?
function editor.removeHighlight(onlySelected)
    local paths = onlySelected and editor.spawnedUI.selectedPaths or editor.spawnedUI.paths

    for _, selected in pairs(paths) do
        if utils.isA(selected.ref, "spawnableElement") then
            selected.ref.spawnable:setOutline(0)
        end
    end
end

---Applies outline highlight to all currently selected spawnable elements.
function editor.addHighlightToSelected()
    if not settings.outlineSelected or not selectedVisualizersEnabled() then
        return
    end

    for _, selected in pairs(editor.spawnedUI.selectedPaths) do
        if utils.isA(selected.ref, "spawnableElement") then
            selected.ref.spawnable:setOutline(settings.outlineColor + 1)
        end
    end
end

---Builds a normalized world ray from screen coordinates.
---@param x number? Defaults to the mouse X position
---@param y number? Defaults to the mouse Y position
---@return Vector4 ray
function editor.getScreenToWorldRay(x, y)
    if not x or not y then
        x, y = ImGui.GetMousePos()
    end
    local width, height = GetDisplayResolution()
    local _, ray = editor.camera.screenToWorld((x / width * 2) - 1, - ((y / height * 2) - 1))

    return ray:Normalize()
end

---Raycasts from the camera through the cursor.
---@param excludeIds table<number, boolean>? Optional lookup table of element IDs to ignore.
---@param usePhysical boolean? When true (default), physical raycast hits can override spawnable hits.
---@return { hit: boolean, isNode: boolean, allHits: table[], result: table? }? hitData Nil when there is no player.
function editor.getCursorSceneHit(excludeIds, usePhysical)
    local player = GetPlayer()
    if not player then
        return nil
    end

    local origin = player:GetFPPCameraComponent():GetLocalToWorld():GetTranslation()

    return editor.getRaySceneIntersection(editor.getScreenToWorldRay(), origin, excludeIds, usePhysical ~= false)
end

---Finds the nearest spawned or physical ray intersection.
---@param ray Vector4 Normalized ray direction.
---@param origin Vector4 Ray origin in world space.
---@param excludeIds table<number, boolean>? Optional lookup table of element IDs to ignore.
---@param usePhysical boolean When true, physical raycast hits can override spawnable hits if closer.
---@return { hit: boolean, isNode: boolean, allHits: table[], result: table? } hitData
function editor.getRaySceneIntersection(ray, origin, excludeIds, usePhysical)
    local hits = {}

    for _, element in pairs(editor.spawnedUI.paths) do
        if element.ref.visible and not element.ref:isLocked() and utils.isA(element.ref, "spawnableElement") then
            local hit = element.ref.spawnable:calculateIntersection(origin, ray)

            if hit.hit and (not excludeIds or (excludeIds and not excludeIds[element.ref.id])) then
                hit.element = element.ref
                table.insert(hits, hit)
            end
        end
    end

    -- The locomotion observer initializes this after the player moves.
    local raycast = editor.interface
        and editor.interface:RaycastWithASingleGroup(origin, utils.addVector(origin, utils.multVector(ray, 9999)), "PlayerBlocker")
        or nil
    local physicalHit = raycast ~= nil and raycast:IsValid()

    if #hits == 0 then
        if physicalHit then
            return {
                result = {
                    position = Vector4.Vector3To4(raycast.position),
                    normal = Vector4.Vector3To4(raycast.normal)
                },
                isNode = false,
                hit = true,
                allHits = hits
            }
        end

        return { hit = false, isNode = false, allHits = hits }
    end

    table.sort(hits, function (a, b)
        return a.distance < b.distance
    end)

    -- Prefer nested hits inside the primary bounding box.
    local bestHitIdx = 1
    while bestHitIdx + 1 <= #hits and intersection.BBoxInsideBBox(hits[bestHitIdx].objectOrigin, hits[bestHitIdx].objectRotation, hits[bestHitIdx].bBox, hits[bestHitIdx + 1].objectOrigin, hits[bestHitIdx + 1].objectRotation, intersection.scaleBBox(hits[bestHitIdx + 1].bBox, Vector4.new(0.85, 0.85, 0.85))) do
        bestHitIdx = bestHitIdx + 1
    end
    bestHitIdx = math.min(bestHitIdx, #hits)

    if physicalHit and usePhysical then
        local distance = Vector4.Vector3To4(raycast.position):Distance(origin)

        if distance + 0.1 < hits[bestHitIdx].distance or distance < 0.1 then
            return {
                result = {
                    position = Vector4.Vector3To4(raycast.position),
                    normal = Vector4.Vector3To4(raycast.normal)
                },
                isNode = false,
                hit = true,
                allHits = hits
            }
        end
    end

    return {
        result = hits[bestHitIdx],
        isNode = true,
        hit = true,
        allHits = hits
    }
end

---Selects the spawnable element currently under the cursor.
function editor.setTarget()
    local ray = editor.getScreenToWorldRay()
    local hit = editor.getRaySceneIntersection(ray, GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation(), nil, false)
    if not hit.hit or (not hit.isNode and #hit.allHits == 0) then return end -- or not hit.isNode | for now allow selecing through physical objects

    hit = hit.result
    if hit.element:isLocked() then return end

    if not editor.spawnedUI.multiSelectActive() then
        editor.spawnedUI.unselectAll()
    end

    if hit.element.selected then
        hit.element:setSelected(false)
    else
        hit.element:expandAllParents()
        editor.spawnedUI.scrollToSelected = true
        hit.element:setSelected(true)
        editor.spawnedUI.ensureCache()
        editor.addHighlightToSelected()
    end
end

---Updates transform-gizmo arrow highlight for the currently selected spawnable element.
function editor.updateArrowColor()
    local selected = editor.getSelected()
    if selected and utils.isA(selected, "componentTransform") then
        selected = selected.owner
    end

    if not selected or not utils.isA(selected, "spawnableElement") then return end

    -- Light only the gizmo that performs the transform: the rings for a rotation, the arrows otherwise.
    if editor.rotate or editor.ringDrag then
        visualizer.highlightArrow(selected.spawnable:getEntity(), "none", editor.currentAxis)
    else
        visualizer.highlightArrow(selected.spawnable:getEntity(), editor.currentAxis, "none")
    end
end

---Switches the split gizmo between the move arrows (`"move"`) and the rotation rings (`"rotate"`).
---@param mode "move"|"rotate"
function editor.setGizmoMode(mode)
    if visualizer.gizmoMode == mode or editor.currentAxis ~= "none" then return end

    visualizer.gizmoMode = mode
    editor.hoveredArrow = "none"
    editor.hoveredRing = "none"

    if not editor.spawnedUI then return end
    for _, path in pairs(editor.spawnedUI.selectedPaths) do
        local element = path.ref
        if utils.isA(element, "spawnableElement") and element.spawnable:isSpawned() then
            local entity = element.spawnable:getEntity()
            visualizer.showArrows(entity, element.visualizerState)
            if element.visualizerState then
                visualizer.setArrowScale(entity, element.spawnable:getScaledArrowSize())
            end
        end
    end
end

local POSITION_DIRECTIONS = { x = true, y = true, z = true, relX = true, relY = true, relZ = true }
local ROTATION_DIRECTIONS = { pitch = true, roll = true, yaw = true }

---With separate gizmos, hovering a position field shows the arrows and a rotation field the
---rings, so the right gizmo shows outside 3D mode too, where G and R do nothing.
---@param direction string Hovered transform field, as passed to `setVisualizerDirection`.
function editor.followTransformHover(direction)
    if settings.gizmoRingMode ~= "split" then return end

    if POSITION_DIRECTIONS[direction] then
        editor.setGizmoMode("move")
    elseif ROTATION_DIRECTIONS[direction] then
        editor.setGizmoMode("rotate")
    end
end

---Scales selected gizmos for camera distance while editor mode is active.
function editor.updateArrowScale()
    if not editor.active then return end
    if not editor.spawnedUI or not GetPlayer() then return end

    for _, path in pairs(editor.spawnedUI.selectedPaths) do
        local element = path.ref
        if utils.isA(element, "spawnableElement") and element.visualizerState and element.spawnable:isSpawned() then
            local entity = element.spawnable:getEntity()
            if entity then
                visualizer.setArrowScale(entity, element.spawnable:getScaledArrowSize())
                -- Quarter rings follow the camera, but hold still while one is dragged.
                if not editor.ringDrag then
                    visualizer.updateRingQuarters(entity)
                end
            end
        end
    end
end

---Restores visible gizmos to their base scale.
function editor.resetArrowScale()
    if not editor.spawnedUI then return end

    if editor.spawnedUI.ensureCache then
        editor.spawnedUI.ensureCache()
    end

    -- Use only the user multiplier, independent of `editor.active`.
    local baseFactor = settings.arrowSizeMultiplier or 1.0

    for _, path in pairs(editor.spawnedUI.paths) do
        local element = path.ref
        if utils.isA(element, "spawnableElement") and element.visualizerState and element.spawnable:isSpawned() then
            local entity = element.spawnable:getEntity()
            if entity then
                visualizer.setArrowScale(entity, element.spawnable:getScaledArrowSize(baseFactor))
            end
        end
    end
end

---Resets cached drag deltas when the active transform axis changes.
function editor.updateCurrentAxis()
    if not editor.grab and not editor.rotate and not editor.scale then return end

    if editor.currentAxis ~= "none" then
        local element = editor.getSelected()
        if not element then return end

        element:setRotation(editor.originalRotation)
        element:setPosition(editor.originalPosition)
        if editor.scale then
            element:setScale(editor.originalScale, false) -- Avoid updating unless necessary, to fix flickering with e.g. colliders
        end

        -- Might remove this, makes things snap to cursor instantly (might be good, might be bad)
        editor.originalDiff.pos = nil
        editor.originalDiff.rot = nil
        editor.originalDiff.scale = nil
        editor.originalRotationQuat = nil
        editor.rotationAxisWorld = nil
        clearGroupRotationDragState()
    end
end

---Starts a transform mode for the current selection.
---@param transformationType "translate"|"rotate"|"scale" Transform mode to activate.
function editor.toggleTransform(transformationType)
    if editor.currentAxis ~= "none" then return end

    local selected = editor.getSelected()

    if selected and utils.isA(selected, "positionable") then
        editor.grab = transformationType == "translate" and true or false
        editor.rotate = transformationType == "rotate" and true or false

        if transformationType == "scale" and not selected.hasScale then
            return
        elseif transformationType == "scale" then
            editor.scale = true
        end

        editor.originalPosition = Vector4.new(selected:getPosition())
        editor.originalRotation = EulerAngles.new(selected:getRotation())
        editor.originalScale = Vector4.new(selected:getScale())
        editor.currentAxis = "all"
        editor.updateArrowColor()
        input.trackNumeric(true)
    end
end

---Records the current transform change into history and finalizes edited state.
function editor.recordChange()
    local element = editor.getSelected()
    local newPosition = Vector4.new(element:getPosition())
    local newRotation = EulerAngles.new(element:getRotation())
    local newScale = Vector4.new(element:getScale())

    -- Rotation first: rotating a group moves its centre.
    element:setRotation(editor.originalRotation)
    element:setPosition(editor.originalPosition)
    element:setScale(editor.originalScale, false)
    if utils.isA(element, "spawnableElement") or utils.isA(element, "componentTransform") then
        history.addAction(history.getElementChange(element))
    else
        history.addAction(history.getMultiSelectChange(element.childs))
    end
    element:setRotation(newRotation)
    element:setPosition(newPosition)
    element:setScale(newScale, true)
    element:onEdited()

    -- Runs after the history snapshot, so whatever it changes is undone with the move.
    if element.spawnable and element.spawnable.onEditorMoveEnd then
        element.spawnable:onEditorMoveEnd()
    end

    editor.originalDiff.pos = nil
    editor.originalDiff.rot = nil
    editor.originalDiff.scale = nil
    editor.originalRotationQuat = nil
    editor.rotationAxisWorld = nil
    clearGroupRotationDragState()
end

local RING_PICK_SAMPLES = 8 -- Points sampled per ring sector.

---Returns the rotation ring under the cursor ray: "x", "y", "z" or "none", and the ring point it
---was picked at. Samples the sectors the rings currently show and takes the one nearest the ray,
---so a ring seen edge-on can be picked as well as one seen face-on.
---@param entity entEntity
---@param ringsComponent entMeshComponent
---@param origin Vector4 Ray origin.
---@param ray Vector4 Normalized ray direction.
---@param gizmoSize visualizerScale Current gizmo scale.
---@return string axis
---@return Vector4? point
local function pickRing(entity, ringsComponent, origin, ray, gizmoSize)
    local ok, transform = pcall(function ()
        return ringsComponent:GetLocalToWorld()
    end)
    if not ok or not transform then return "none", nil end

    local rotation = transform:GetRotation()
    local center = transform:GetTranslation()
    local size = math.max(gizmoSize.x, gizmoSize.y, gizmoSize.z) * visualizer.getRingScaleFactor()
    local radius = visualizer.ringRadius * size
    local tolerance = 0.08 * size

    local nearMask = tonumber(ringsComponent.chunkMask) or 0
    local far = entity:FindComponentByName("rings_far")
    local farMask = far and far:IsEnabled() and tonumber(far.chunkMask) or 0

    local cx, cy, cz = center.x - origin.x, center.y - origin.y, center.z - origin.z
    local rx, ry, rz = ray.x, ray.y, ray.z
    local sectors = visualizer.ringSectors
    local sectorAngle = 2 * math.pi / sectors

    local best, bestScore, bestPoint = "none", math.huge, nil
    for _, axis in ipairs({ "x", "y", "z" }) do
        local u, v = visualizer.getRingBasis(axis, rotation)
        for sector = 0, sectors - 1 do
            if visualizer.isRingSectorShown(nearMask, axis, sector) or visualizer.isRingSectorShown(farMask, axis, sector) then
                for i = 0, RING_PICK_SAMPLES - 1 do
                    local angle = (sector + (i + 0.5) / RING_PICK_SAMPLES) * sectorAngle
                    local c, s = math.cos(angle) * radius, math.sin(angle) * radius
                    local px = cx + u.x * c + v.x * s
                    local py = cy + u.y * c + v.y * s
                    local pz = cz + u.z * c + v.z * s
                    local t = px * rx + py * ry + pz * rz
                    if t > 0 then
                        local dx, dy, dz = px - rx * t, py - ry * t, pz - rz * t
                        local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
                        -- Distance over depth ranks samples by how close they look on screen.
                        if distance <= tolerance and distance / t < bestScore then
                            best, bestScore = axis, distance / t
                            bestPoint = Vector4.new(px + origin.x, py + origin.y, pz + origin.z, 0)
                        end
                    end
                end
            end
        end
    end

    return best, bestPoint
end

---Updates hovered transform arrow based on cursor-to-gizmo intersection tests.
function editor.checkArrow()
    if editor.currentAxis == "none" and (editor.handleCapture.hovered or editor.handleCapture.dragging) then
        if (editor.hoveredArrow ~= "none" or editor.hoveredRing ~= "none") and #editor.spawnedUI.selectedPaths == 1 then
            local selected = editor.spawnedUI.selectedPaths[1].ref.spawnable
            if selected and selected:getEntity() then
                visualizer.highlightArrow(selected:getEntity(), "none")
            end
        end
        editor.hoveredArrow = "none"
        editor.hoveredRing = "none"
        return
    end

    if #editor.spawnedUI.selectedPaths ~= 1 or editor.currentAxis ~= "none" then
        editor.hoveredArrow = "none"
        editor.hoveredRing = "none"
        return
    end

    -- Hover is frozen from the press, so leaving the handle before the drag threshold keeps the drag.
    if ImGui.IsMouseDown(0) and not ImGui.IsMouseClicked(0) then
        return
    end

    local selected = editor.spawnedUI.selectedPaths[1].ref.spawnable
    if not selected or not selected:isSpawned() then return end

    local ray = editor.getScreenToWorldRay()
    local arrowSize = selected:getScaledArrowSize()
    local arrowWidth = 0.04 * math.max(arrowSize.x, arrowSize.y, arrowSize.z)
    local entityRef = selected:getEntity()
    if not entityRef then
        editor.hoveredArrow = "none"
        return
    end

    local arrowsComponent = entityRef:FindComponentByName("arrows")
    if not arrowsComponent then
        editor.hoveredArrow = "none"
        return
    end

    local okArrowTransform, arrowTransform = pcall(function ()
        return arrowsComponent:GetLocalToWorld()
    end)
    if not okArrowTransform or not arrowTransform then
        editor.hoveredArrow = "none"
        return
    end

    local rotation = arrowTransform:GetRotation()
    local position = arrowTransform:GetTranslation()
    local cameraPosition = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation()

    local xHit = intersection.getBoxIntersection(GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation(), ray, position, rotation, {
        min = { x = 0, y = -arrowWidth, z = -arrowWidth },
        max = { x = arrowSize.x * 2, y = arrowWidth, z = arrowWidth }
    })

    local yHit = intersection.getBoxIntersection(GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation(), ray, position, rotation, {
        min = { x = -arrowWidth, y = 0, z = -arrowWidth },
        max = { x = arrowWidth, y = arrowSize.y * 2, z = arrowWidth }
    })

    local zHit = intersection.getBoxIntersection(GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation(), ray, position, rotation, {
        min = { x = -arrowWidth, y = -arrowWidth, z = 0 },
        max = { x = arrowWidth, y = arrowWidth, z = arrowSize.z * 2 }
    })

    if not arrowsComponent:IsEnabled() then
        editor.hoveredArrow = "none"
    elseif zHit.hit then
        editor.hoveredArrow = "z"
    elseif xHit.hit then
        editor.hoveredArrow = "x"
    elseif yHit.hit then
        editor.hoveredArrow = "y"
    else
        editor.hoveredArrow = "none"
    end

    editor.hoveredRing = "none"
    editor.ringGrabPoint = nil
    local ringsComponent = entityRef:FindComponentByName("rings")
    if editor.hoveredArrow == "none" and ringsComponent and ringsComponent:IsEnabled() then
        editor.hoveredRing, editor.ringGrabPoint = pickRing(entityRef, ringsComponent, cameraPosition, ray, arrowSize)
    end

    visualizer.highlightArrow(selected:getEntity(), editor.hoveredArrow, editor.hoveredRing)
end

---Returns camera-relative cursor movement from a world position.
---@param position Vector4 World-space pivot point used for the reference plane.
---@return Vector4 relativeDelta Camera-relative delta from pivot to cursor-plane hit.
function editor.getScreenRelativeToPoint(position)
    local cam = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation()
    local normal = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetRotation():GetForward()
    normal.x = -normal.x
    normal.y = -normal.y
    normal.z = -normal.z

    local hit = intersection.getPlaneIntersection(cam, editor.getScreenToWorldRay(), position, normal)
    local dir = utils.subVector(hit.position, position)

    local diff = Quaternion.MulInverse(EulerAngles.new(0, 0, 0):ToQuat(), GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetRotation():ToQuat())

    return diff:Transform(dir)
end

local RING_WEDGE_COLORS = {
    x = { fill = 0x403B3BFF, edge = 0xC03B3BFF },
    y = { fill = 0x4045DD3B, edge = 0xC045DD3B },
    z = { fill = 0x40FF8C4A, edge = 0xC0FF8C4A }
}

-- Below this |cos| between the cursor ray and the ring axis, a ring drag follows the ring's tangent
-- instead of the cursor's angle in the ring plane, which is unstable that close to edge-on.
local RING_PLANE_MIN_COS = 0.25

---Builds the angle wedge for a ring drag starting now: centred on the rings, its first edge
---pointing at the picked ring point, plus how the drag is measured (`mode`).
---@param axis Vector4 World rotation axis.
---@param fallbackCenter Vector4 Used when the rings component has no transform.
---@return table?
local function getRingWedge(axis, fallbackCenter)
    local path = editor.spawnedUI.selectedPaths[1]
    local spawnable = path and path.ref.spawnable
    local entity = spawnable and spawnable:getEntity()
    local rings = entity and entity:FindComponentByName("rings")
    if not rings then return nil end

    local center = rings:GetLocalToWorld():GetTranslation() or fallbackCenter
    local size = spawnable:getScaledArrowSize()
    local radius = visualizer.ringRadius * math.max(size.x, size.y, size.z) * visualizer.getRingScaleFactor()

    local cameraPosition = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation()
    local ray = editor.getScreenToWorldRay()
    local startDir
    if editor.ringGrabPoint then
        startDir = utils.subVector(editor.ringGrabPoint, center)
    else
        local hit = intersection.getPlaneIntersection(cameraPosition, ray, center, axis)
        if hit.hit then
            startDir = utils.subVector(hit.position, center)
        end
    end
    if startDir then
        startDir = utils.subVector(startDir, utils.multVector(axis, startDir:Dot(axis)))
    end
    if not startDir or Vector4.Length(startDir) < 1e-4 then
        local helper = math.abs(axis.z) < 0.9 and Vector4.new(0, 0, 1, 0) or Vector4.new(1, 0, 0, 0)
        startDir = Vector4.Cross(helper, axis)
    end
    startDir = Vector4.Normalize(startDir)

    return {
        center = center,
        radius = radius,
        axis = axis,
        startDir = startDir,
        sideDir = Vector4.Normalize(Vector4.Cross(axis, startDir)),
        mode = math.abs(ray:Dot(axis)) >= RING_PLANE_MIN_COS and "plane" or "tangent",
        colors = RING_WEDGE_COLORS[editor.currentAxis] or RING_WEDGE_COLORS.z,
        angle = 0
    }
end

---Returns the cursor's angle for the rotation in progress, in degrees, and whether it wraps at 360.
---A ring drag measures it in the ring plane, or as arc length along the ring's tangent at the
---picked point when the ring is near edge-on; keyboard rotation uses the screen angle round the pivot.
---@param position Vector4 Rotation pivot.
---@return number angle
---@return boolean periodic
local function getRotationDragAngle(position)
    local wedge = editor.ringWedge
    local cameraPosition = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation()

    if wedge and wedge.mode == "plane" then
        local hit = intersection.getPlaneIntersection(cameraPosition, editor.getScreenToWorldRay(), wedge.center, wedge.axis)
        if hit.hit and hit.distance > 0 then
            local offset = utils.subVector(hit.position, wedge.center)
            return math.deg(math.atan2(offset:Dot(wedge.sideDir), offset:Dot(wedge.startDir))), true
        end
        return editor.rotationLastAngle or 0, true
    elseif wedge then
        local grab = utils.addVector(wedge.center, utils.multVector(wedge.startDir, wedge.radius))
        local t = intersection.getTClosestToRay(grab, wedge.sideDir, cameraPosition, editor.getScreenToWorldRay())
        return math.deg(t / wedge.radius), false
    end

    local dir = editor.getScreenRelativeToPoint(position):Normalize()
    return math.deg(math.atan2(dir.z, dir.x)) * editor.rotationDragSign, true
end

---Draws the angle swept so far while a rotation ring is dragged.
local function drawRingWedge()
    local wedge = editor.ringWedge
    if not editor.ringDrag or editor.currentAxis == "none" or not wedge then return end

    local screen, drawList = projectedWireframe.beginOverlay("##wb-ring-wedge-overlay-wui")
    if not screen then return end

    projectedWireframe.drawWorldWedge(drawList, screen, wedge.center, wedge.radius, wedge.startDir, wedge.sideDir, wedge.angle, {
        fillColor = wedge.colors.fill,
        color = wedge.colors.edge,
        thickness = 2 * style.viewSize
    })

    projectedWireframe.endOverlay()
end

---Applies live translation/rotation/scale updates while the current transform interaction is active.
function editor.updateDrag()
    local dragging = ImGui.IsMouseDragging(0, style.draggingThreshold) and not (editor.grab or editor.rotate or editor.scale)
    if dragging then
        -- Do not let UI drags reuse a stale hovered arrow.
        if not input.isUIInputActive() then
            if editor.hoveredArrow ~= "none" then
                editor.currentAxis = editor.hoveredArrow
                editor.ringDrag = false
            elseif editor.hoveredRing ~= "none" then
                editor.currentAxis = editor.hoveredRing
                editor.ringDrag = true
            end
        end
    elseif not editor.grab and not editor.rotate and not editor.scale then
        if editor.currentAxis ~= "none" then
            editor.recordChange()
        end

        editor.currentAxis = "none"
        editor.ringDrag = false
    end

    if editor.currentAxis == "none" then return end

    ---@type positionable
    local selected = editor.getSelected()

    if not selected then
        editor.currentAxis = "none"
        return
    end

    local rotation = selected:getRotation()
    local position = selected:getPosition()
    local scale = selected:getScale()

    local axis = {
        x = { mult = 0, dir = rotation:GetRight() },
        y = { mult = 0, dir = rotation:GetForward() },
        z = { mult = 0, dir = rotation:GetUp() },
    }

    if editor.currentAxis:find("x") then
        axis.x.mult = 1
    end
    if editor.currentAxis:find("y") then
        axis.y.mult = 1
    end
    if editor.currentAxis:find("z") then
        axis.z.mult = 1
    end

    if editor.currentAxis == "all" and editor.scale then
        axis.x.mult = 1
        axis.y.mult = 1
        axis.z.mult = 1
    end

    local offset = Vector4.new(0, 0, 0, 0)
    for key, data in pairs(axis) do
        if data.mult ~= 0 then
            local t, _ = intersection.getTClosestToRay(position, data.dir, GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation(), editor.getScreenToWorldRay())
            offset[key] = t
        end
    end

    local diff = rotation:ToQuat():Transform(offset)

    if not editor.originalDiff.pos then
        editor.originalDiff.pos = diff

        editor.originalPosition = Vector4.new(position)
        editor.originalRotation = EulerAngles.new(rotation)
        editor.originalScale = Vector4.new(scale)
    end

    if (editor.grab or dragging) and not editor.ringDrag then
        selected:setPositionDelta(Vector4.new(diff.x - editor.originalDiff.pos.x, diff.y - editor.originalDiff.pos.y, diff.z - editor.originalDiff.pos.z))
        if selected.spawnable and selected.spawnable.onEditorMove then
            selected.spawnable:onEditorMove()
        end
    elseif editor.rotate or editor.ringDrag then
        if not editor.originalDiff.rot then
            editor.originalRotationQuat = editor.originalRotation:ToQuat()
            if selected.beginRotationDrag and utils.isA(selected, "positionableGroup") then
                selected:beginRotationDrag()
            end

            if axis.x.mult == 1 and axis.y.mult == 0 and axis.z.mult == 0 then
                editor.rotationAxisWorld = editor.originalRotationQuat:GetRight():Normalize()
            elseif axis.x.mult == 0 and axis.y.mult == 1 and axis.z.mult == 0 then
                editor.rotationAxisWorld = editor.originalRotationQuat:GetForward():Normalize()
            elseif axis.x.mult == 0 and axis.y.mult == 0 and axis.z.mult == 1 then
                editor.rotationAxisWorld = editor.originalRotationQuat:GetUp():Normalize()
            else
                editor.rotationAxisWorld = nil
            end

            -- The screen angle turns counter-clockwise; round an axis pointing away from the camera
            -- the same rotation turns clockwise, so it is flipped to follow the cursor.
            editor.rotationDragSign = 1
            editor.ringWedge = nil
            if editor.rotationAxisWorld then
                local forward = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetRotation():GetForward()
                if editor.rotationAxisWorld:Dot(forward) > 0 then
                    editor.rotationDragSign = -1
                end
                if editor.ringDrag then
                    editor.ringWedge = getRingWedge(editor.rotationAxisWorld, position)
                end
            end

            editor.originalDiff.rot = getRotationDragAngle(position)
            editor.rotationLastAngle = editor.originalDiff.rot
            editor.rotationSwept = 0
        end

        -- Accumulated frame to frame, so the angle keeps counting past +-180.
        local angle, periodic = getRotationDragAngle(position)
        local turned = angle - editor.rotationLastAngle
        if periodic then
            turned = (turned + 180) % 360 - 180
        end
        editor.rotationSwept = editor.rotationSwept + turned
        editor.rotationLastAngle = angle

        local swept = editor.rotationSwept
        local step = settings.rotationSnapStep or 0
        if step > 0 and (ImGui.IsKeyDown(ImGuiKey.LeftShift) or ImGui.IsKeyDown(ImGuiKey.RightShift)) then
            swept = math.floor(swept / step + 0.5) * step
        end

        -- A typed value is added as is, not snapped.
        local angleDelta = swept + input.getNumeric(0)

        if editor.ringWedge then
            editor.ringWedge.angle = angleDelta
        end

        if editor.ringDrag then
            ImGui.SetTooltip(string.format("%s %+.1f\194\176", string.upper(editor.currentAxis), angleDelta))
        end

        if editor.rotationAxisWorld and editor.originalRotationQuat then
            local stepQuat = Quaternion.SetAxisAngle(editor.rotationAxisWorld, Deg2Rad(angleDelta))
            local targetQuat = utils.multQuat(stepQuat, editor.originalRotationQuat)
            if selected.applyRotationDrag and utils.isA(selected, "positionableGroup") then
                selected:applyRotationDrag(stepQuat, targetQuat, targetQuat:ToEulerAngles())
            else
                selected:setRotation(targetQuat:ToEulerAngles())
            end
        else
            local original = EulerAngles.new(editor.originalRotation)
            original.pitch = original.pitch + angleDelta * axis.x.mult
            original.roll = original.roll + angleDelta * axis.y.mult
            original.yaw = original.yaw + angleDelta * axis.z.mult

            selected:setRotation(original)
        end
    elseif editor.scale then
        local distance = Vector4.Length(editor.getScreenRelativeToPoint(position))

        if not editor.originalDiff.scale then
            editor.originalDiff.scale = distance
        end

        local original = Vector4.new(editor.originalScale)
        original.x = (original.x * (axis.x.mult == 1 and input.getNumeric(1) or 1)) + (distance - editor.originalDiff.scale) * axis.x.mult
        original.y = (original.y * (axis.y.mult == 1 and input.getNumeric(1) or 1)) + (distance - editor.originalDiff.scale) * axis.y.mult
        original.z = (original.z * (axis.z.mult == 1 and input.getNumeric(1) or 1)) + (distance - editor.originalDiff.scale) * axis.z.mult

        selected:setScale(original, false)
    end
end

---Returns a point in front of the active viewport camera.
---@param distance number Forward distance in meters.
---@return Vector4 worldPosition Target point in world space.
---@return Vector4 relativeForward Unadjusted camera-space forward vector returned by `camera.screenToWorld`.
function editor.getForward(distance)
    local relativeForward = Vector4.new(0, 1, 0, 0)
    local position = editor.getCameraPosition()
    local forward = editor.getCameraForward()

    if not position or not forward then
        return Vector4.new(0, 0, 0, 0), relativeForward
    end

    if editor.active then
        local screenWidth, _ = GetDisplayResolution()
        local viewportStart = settings.editorDockLeft and settings.editorWidth or 0
        local x = viewportStart + ((screenWidth - settings.editorWidth) / 2)

        local adjusted
        relativeForward, adjusted = editor.camera.screenToWorld((x / screenWidth * 2) - 1, 0)
        adjusted = adjusted:Normalize()
        distance = distance / math.cos(math.rad(Vector4.GetAngleBetween(forward, adjusted)))
        forward = adjusted
    end

    return utils.addVector(position, utils.multVector(forward, distance)), relativeForward
end

---Draws the depth-selection popup used to choose between overlapping hits.
function editor.drawDepthSelect()
    if not editor.active or not editor.depthSelectOpen then return end

    local x, y = ImGui.GetMousePos()
    ImGui.SetNextWindowPos(x + 10 * style.viewSize, y + 10 * style.viewSize, ImGuiCond.Appearing)

    ImGui.PushStyleColor(ImGuiCol.TitleBgActive, 0, 0, 0, 1)
    editor.depthSelectOpen = ImGui.Begin("Depth Selection##wb-wui", true, ImGuiWindowFlags.NoResize + ImGuiWindowFlags.AlwaysAutoResize + ImGuiWindowFlags.NoCollapse)
    editor.depthSelectOpen = editor.depthSelectOpen and ImGui.IsWindowFocused(ImGuiHoveredFlags.ChildWindows)
    ImGui.PopStyleColor()

    if editor.depthSelectOpen then
        for _, hit in pairs(editor.depthSelectElements) do
            style.mutedText(string.format("[%.2f m]", hit.distance))

            ImGui.SameLine(editor.depthElementsMaxWidth + 10 * style.viewSize)

            ImGui.BeginDisabled(hit.element:isLocked())
            if ImGui.Selectable(hit.element.name, false) then
                editor.spawnedUI.unselectAll()
                hit.element:setSelected(true)
                editor.depthSelectOpen = false
                editor.spawnedUI.scrollToSelected = true
            end
            ImGui.EndDisabled()
        end

        ImGui.End()
    end
end

---Returns the world-space corners of a spawnable bounding box.
---@param entry spawnable Spawnable entry whose local bounding box is transformed to world space.
---@return Vector4[] corners World-space corner points.
local function calculateSpawnableCorners(entry)
    local bBox = entry:getBBox()

    local corners = {
        Vector4.new(bBox.min.x, bBox.min.y, bBox.min.z, 1),
        Vector4.new(bBox.min.x, bBox.min.y, bBox.max.z, 1),
        Vector4.new(bBox.min.x, bBox.max.y, bBox.min.z, 1),
        Vector4.new(bBox.min.x, bBox.max.y, bBox.max.z, 1),
        Vector4.new(bBox.max.x, bBox.min.y, bBox.min.z, 1),
        Vector4.new(bBox.max.x, bBox.min.y, bBox.max.z, 1),
        Vector4.new(bBox.max.x, bBox.max.y, bBox.min.z, 1),
        Vector4.new(bBox.max.x, bBox.max.y, bBox.max.z, 1)
    }

    for key, corner in pairs(corners) do
        corners[key] = utils.addVector(entry.position, entry.rotation:ToQuat():Transform(corner))
    end

    return corners
end

---Returns whether a value is finite.
---@param value number?
---@return boolean isFiniteValue
local function isFinite(value)
    return value ~= nil and value == value and value > -math.huge and value < math.huge
end

---Invalidates wireframe caches when spawned UI cache epoch changes.
local function refreshWireframeCaches()
    local cacheEpoch = editor.spawnedUI and editor.spawnedUI.cacheEpoch or -1
    if editor.wireframeCacheEpoch == cacheEpoch then
        return
    end

    editor.wireframeCacheEpoch = cacheEpoch
    editor.wireframeLeafCache = {}
    editor.wireframeBoundsCache = {}
    editor.wireframeMultiLeafCache = nil
end

---Returns cached leaf spawnables for a group.
---@param group positionableGroup Group whose leaf nodes should be collected.
---@return spawnableElement[] leafs Cached list of leaf spawnable elements.
local function getGroupLeafsCached(group)
    local cacheEpoch = editor.spawnedUI and editor.spawnedUI.cacheEpoch or -1
    local cached = editor.wireframeLeafCache[group.id]
    if cached and cached.cacheEpoch == cacheEpoch then
        return cached.leafs
    end

    local leafs = group:getPositionableLeafs()
    editor.wireframeLeafCache[group.id] = {
        cacheEpoch = cacheEpoch,
        leafs = leafs
    }

    return leafs
end

---Appends source spawnables to a target array.
---@param target spawnableElement[]
---@param source spawnableElement[]
local function appendLeafs(target, source)
    for _, leaf in ipairs(source) do
        table.insert(target, leaf)
    end
end

---Compares two numbers within epsilon.
---@param a number?
---@param b number?
---@return boolean equal
local function almostEqual(a, b)
    if a == b then return true end
    if not a or not b then return false end
    return math.abs(a - b) <= 0.0001
end

---Builds group-local bounds from leaf bounding boxes.
---@param leafs spawnableElement[] Leaf spawnable elements used to compute aggregate bounds.
---@param origin Vector4 Group origin in world space.
---@param groupQuat Quaternion Group orientation in world space.
---@return Vector4? minLocal Local-space minimum corner, or nil when bounds cannot be computed.
---@return Vector4? maxLocal Local-space maximum corner, or nil when bounds cannot be computed.
---@return Quaternion? resolvedQuat Same group quaternion when bounds are valid.
local function getLocalBoundsFromLeafs(leafs, origin, groupQuat)
    local minLocal = Vector4.new(math.huge, math.huge, math.huge, 0)
    local maxLocal = Vector4.new(-math.huge, -math.huge, -math.huge, 0)
    local anyCorner = false

    for _, leaf in pairs(leafs) do
        local spawnable = leaf.spawnable
        local bbox = spawnable and spawnable.getBBox and spawnable:getBBox() or nil
        local leafPos = leaf:getPosition()
        local leafQuat = leaf:getRotation():ToQuat()

        if bbox and leafPos and leafQuat then
            local corners = {
                Vector4.new(bbox.min.x, bbox.min.y, bbox.min.z, 0),
                Vector4.new(bbox.min.x, bbox.min.y, bbox.max.z, 0),
                Vector4.new(bbox.min.x, bbox.max.y, bbox.min.z, 0),
                Vector4.new(bbox.min.x, bbox.max.y, bbox.max.z, 0),
                Vector4.new(bbox.max.x, bbox.min.y, bbox.min.z, 0),
                Vector4.new(bbox.max.x, bbox.min.y, bbox.max.z, 0),
                Vector4.new(bbox.max.x, bbox.max.y, bbox.min.z, 0),
                Vector4.new(bbox.max.x, bbox.max.y, bbox.max.z, 0)
            }

            for _, corner in ipairs(corners) do
                local worldPoint = utils.addVector(leafPos, leafQuat:Transform(corner))
                local localPoint = groupQuat:TransformInverse(utils.subVector(worldPoint, origin))

                if isFinite(localPoint.x) and isFinite(localPoint.y) and isFinite(localPoint.z) then
                    minLocal = Vector4.new(math.min(minLocal.x, localPoint.x), math.min(minLocal.y, localPoint.y), math.min(minLocal.z, localPoint.z), 0)
                    maxLocal = Vector4.new(math.max(maxLocal.x, localPoint.x), math.max(maxLocal.y, localPoint.y), math.max(maxLocal.z, localPoint.z), 0)
                    anyCorner = true
                end
            end
        end
    end

    if not anyCorner then
        return nil, nil, nil
    end

    return minLocal, maxLocal, groupQuat
end

---Collects eligible group overlay targets.
---@return table[] targets Overlay target records with `cacheKey`, `origin`, `quat`, and `leafs`.
local function getOverlayTargets()
    refreshWireframeCaches()

    local selectedGroupRoots = {}
    if #editor.spawnedUI.selectedPaths > 1 then
        for _, entry in pairs(editor.spawnedUI.getRoots(editor.spawnedUI.selectedPaths)) do
            if entry.ref and utils.isA(entry.ref, "positionableGroup") then
                table.insert(selectedGroupRoots, entry.ref)
            end
        end
    end

    if #selectedGroupRoots > 1 then
        local multi = editor.spawnedUI.getMultiSelectGroup()
        local signatureParts = {}
        for _, group in ipairs(selectedGroupRoots) do
            table.insert(signatureParts, tostring(group.id))
        end

        local cacheEpoch = editor.spawnedUI and editor.spawnedUI.cacheEpoch or -1
        local signature = table.concat(signatureParts, ";")
        local leafs
        if editor.wireframeMultiLeafCache and editor.wireframeMultiLeafCache.cacheEpoch == cacheEpoch and editor.wireframeMultiLeafCache.signature == signature then
            leafs = editor.wireframeMultiLeafCache.leafs
        else
            leafs = {}
            for _, group in ipairs(selectedGroupRoots) do
                appendLeafs(leafs, getGroupLeafsCached(group))
            end
            editor.wireframeMultiLeafCache = {
                cacheEpoch = cacheEpoch,
                signature = signature,
                leafs = leafs
            }
        end

        return {
            {
                cacheKey = "multi",
                origin = multi:getPosition(),
                quat = multi:getRotation():ToQuat(),
                leafs = leafs
            }
        }
    end

    local targets = {}
    local seen = {}

---Adds an eligible non-root overlay target once.
---@param group positionableGroup? Candidate group to include.
    local function addGroupTarget(group)
        if not group or group.parent == nil or seen[group.id] then
            return
        end

        seen[group.id] = true
        table.insert(targets, {
            cacheKey = tostring(group.id),
            origin = group:getPosition(),
            quat = group:getRotation():ToQuat(),
            leafs = getGroupLeafsCached(group)
        })
    end

    for _, selected in ipairs(editor.spawnedUI.selectedPaths) do
        if selected.ref and utils.isA(selected.ref, "positionableGroup") then
            addGroupTarget(selected.ref)
        end
    end

    for _, hovered in ipairs(editor.spawnedUI.hoveredEntries or {}) do
        if hovered and hovered.hovered and utils.isA(hovered, "positionableGroup") then
            addGroupTarget(hovered)
        end
    end

    return targets
end

---Returns cached local bounds for an overlay target.
---@param target table Overlay target record containing `cacheKey`, `origin`, `quat`, and `leafs`.
---@return Vector4? minLocal Cached or computed local minimum corner.
---@return Vector4? maxLocal Cached or computed local maximum corner.
---@return Quaternion? groupQuat Target orientation used for drawing.
local function getCachedLocalBounds(target)
    if not target.origin or not target.quat then
        return nil, nil, nil
    end

    local cacheEpoch = editor.spawnedUI and editor.spawnedUI.cacheEpoch or -1
    local wireframeEpoch = editor.spawnedUI and editor.spawnedUI.wireframeEpoch or 0
    local cache = editor.wireframeBoundsCache[target.cacheKey]

    if cache
        and cache.cacheEpoch == cacheEpoch
        and cache.wireframeEpoch == wireframeEpoch
        and cache.leafCount == #target.leafs
        and almostEqual(cache.originX, target.origin.x)
        and almostEqual(cache.originY, target.origin.y)
        and almostEqual(cache.originZ, target.origin.z)
        and almostEqual(cache.quatI, target.quat.i)
        and almostEqual(cache.quatJ, target.quat.j)
        and almostEqual(cache.quatK, target.quat.k)
        and almostEqual(cache.quatR, target.quat.r) then
        return cache.minLocal, cache.maxLocal, target.quat
    end

    local minLocal, maxLocal, groupQuat = getLocalBoundsFromLeafs(target.leafs, target.origin, target.quat)
    if not minLocal or not maxLocal or not groupQuat then
        return nil, nil, nil
    end

    editor.wireframeBoundsCache[target.cacheKey] = {
        cacheEpoch = cacheEpoch,
        wireframeEpoch = wireframeEpoch,
        leafCount = #target.leafs,
        originX = target.origin.x,
        originY = target.origin.y,
        originZ = target.origin.z,
        quatI = target.quat.i,
        quatJ = target.quat.j,
        quatK = target.quat.k,
        quatR = target.quat.r,
        minLocal = minLocal,
        maxLocal = maxLocal
    }

    return minLocal, maxLocal, groupQuat
end

---Returns group overlay colors for the current theme.
---@return number frontColor Color for visible/front edges.
---@return number backColor Color for occluded/back edges.
---@return number labelColor Color for distance/label text.
local function getGroupWireframeThemeColors()
    local wireframeColorStyle = settings.wireframeColorStyle or 1
    if wireframeColorStyle == 2 then
        -- Lighter blue wireframe with black text.
        return 0xFFFF7F00, 0x55FF7F00, 0xFF000000
    end

    -- Darker blue wireframe with white text.
    return 0xFF992D00, 0x55992D00, 0xFFDCD8D1
end

---Draws an oriented group bounds wireframe.
---@param target table Overlay target with transform and leaf metadata.
---@param screen table Screen projection helper returned by `projectedWireframe.beginOverlay`.
---@param drawList table ImGui draw list for overlay rendering.
local function drawGroupBounds(target, screen, drawList)
    local minLocal, maxLocal, groupQuat = getCachedLocalBounds(target)
    if not minLocal or not maxLocal or not groupQuat then return end

    local origin = target.origin
    if not origin then return end
    local frontColor, backColor, labelColor = getGroupWireframeThemeColors()

    projectedWireframe.drawOrientedBox(
        drawList,
        screen,
        origin,
        groupQuat,
        minLocal,
        maxLocal,
        {
            frontColor = frontColor,
            backColor = backColor,
            frontThickness = 1.5 * style.viewSize,
            backThickness = 1.2 * style.viewSize,
            fadeNear = 45,
            fadeFar = 175,
            fadeLimit = 0.8,
            originColor = frontColor,
            labelColor = labelColor
        }
    )
end

---Draws bounds overlays for selected or hovered groups when enabled.
local function drawHoveredGroupBounds()
    if not settings.groupWireframeEnabled then return end
    if not editor.spawnedUI or not GetPlayer() then return end
    editor.spawnedUI.ensureCache()

    local targets = getOverlayTargets()
    if #targets == 0 then return end

    local screen, drawList = projectedWireframe.beginOverlay("##wb-group-bounds-overlay-wui")
    if not screen then return end

    for _, target in ipairs(targets) do
        drawGroupBounds(target, screen, drawList)
    end
    projectedWireframe.endOverlay()
end

---Collects spawnables with streaming-range visuals.
---@return table[] targets Array of `{ range, refPoint }` records.
local function getStreamingRangeTargets()
    editor.spawnedUI.ensureCache()

    local targets = {}
    for _, entry in ipairs(editor.spawnedUI.paths) do
        local element = entry.ref
        if element
            and element.visible
            and not element.hiddenByParent
            and utils.isA(element, "spawnableElement")
            and element.spawnable
            and element.spawnable.visualizeStreamingRange
            and element.spawnable:isSpawned() then
            local spawnable = element.spawnable
            local range = tonumber(spawnable.primaryRange) or 0
            local refPoint = spawnable:getStreamingReferencePoint()

            if refPoint and range > 0 then
                table.insert(targets, {
                    range = range,
                    refPoint = refPoint
                })
            end
        end
    end

    return targets
end

---Tests a point against an axis-aligned streaming box.
---@param point Vector4 Point to test.
---@param center Vector4 Center of the streaming box.
---@param range number Half-extent applied on all axes.
---@return boolean inside True when point lies inside the box bounds.
local function isInsideStreamingBox(point, center, range)
    return projectedWireframe.isInsideStreamingExtents(point, center, range, range, range)
end

---Draws streaming-range overlays for eligible spawned elements.
local function drawSpawnableStreamingRanges()
    if not editor.camera or not editor.spawnedUI or not GetPlayer() then return end

    local targets = getStreamingRangeTargets()
    if #targets == 0 then return end

    local screen, drawList = projectedWireframe.beginOverlay("##wb-streaming-range-overlay-wui")
    if not screen then return end

    local playerPos = GetPlayer():GetWorldPosition()
    local identityQuat = EulerAngles.new(0, 0, 0):ToQuat()

    for _, target in ipairs(targets) do
        local inside = isInsideStreamingBox(playerPos, target.refPoint, target.range)
        local color, labelColor = projectedWireframe.getStreamingThemeColors(inside)

        projectedWireframe.drawOrientedBox(
            drawList,
            screen,
            target.refPoint,
            identityQuat,
            Vector4.new(-target.range, -target.range, -target.range, 0),
            Vector4.new(target.range, target.range, target.range, 0),
            {
                frontColor = color,
                backColor = inside and 0x5500FF00 or 0x550000FF,
                frontThickness = 1.5 * style.viewSize,
                backThickness = 1.2 * style.viewSize,
                fadeNear = 45,
                fadeFar = 175,
                fadeLimit = 0.8,
                originColor = color,
                labelColor = labelColor,
                originDistance = utils.distanceVector(playerPos, target.refPoint)
            }
        )
    end

    projectedWireframe.endOverlay()
end

---Draws spawnable viewport overlays in one shared window.
local function drawSpawnableViewportOverlays()
    editor.handleCapture.hovered = false
    editor.handleCapture.dragging = false
    if not editor.camera or not editor.spawnedUI or not GetPlayer() then return end

    editor.spawnedUI.ensureCache()

    local targets = {}
    for _, entry in ipairs(editor.spawnedUI.paths) do
        local element = entry.ref
        if element
            and element.visible
            and not element.hiddenByParent
            and utils.isA(element, "spawnableElement")
            and element.spawnable
            and type(element.spawnable.drawViewportOverlay) == "function"
            and (type(element.spawnable.wantsViewportOverlay) ~= "function" or element.spawnable:wantsViewportOverlay())
            and (element.spawnable:isSpawned() or element.spawnable.wantsViewportOverlayWhenUnspawned == true) then
            table.insert(targets, element.spawnable)
        end
    end

    if #targets == 0 then return end

    local screen, drawList = projectedWireframe.beginOverlay("##wb-spawnable-viewport-overlay-wui")
    if not screen then return end

    for _, spawnable in ipairs(targets) do
        spawnable:drawViewportOverlay(screen, drawList)
    end

    projectedWireframe.endOverlay()
end

---Returns the selected lift when door helpers are enabled.
---@return { lift: spawnable }?
local function resolveSelectedLiftDoorHelperContext()
    if not editor.spawnedUI then
        return nil
    end

    editor.spawnedUI.ensureCache()

    if #editor.spawnedUI.selectedPaths ~= 1 then
        return nil
    end

    local selectedEntry = editor.spawnedUI.selectedPaths[1]
    local selectedRef = selectedEntry and selectedEntry.ref or nil
    if not selectedRef or not utils.isA(selectedRef, "spawnableElement") then
        return nil
    end

    local lift = selectedRef.spawnable
    if not lift or lift.modulePath ~= "entity/device" then
        return nil
    end

    if tostring(lift.deviceClassName or "") ~= "LiftControllerPS" then
        return nil
    end

    if lift.showDoorsHelper ~= true then
        return nil
    end

    if not lift.isSpawned or not lift:isSpawned() then
        return nil
    end

    return {
        lift = lift
    }
end

---Returns door marker colors for the current theme.
---@param index integer
---@return integer markerColor
---@return integer labelColor
local function getElevatorDoorMarkerThemeColors(index)
    local wireframeColorStyle = settings.wireframeColorStyle or 1

    if wireframeColorStyle == 2 then
        local colorByDoor = {
            [1] = 0xFF5050FF,
            [2] = 0xFFFF7F00,
            [3] = 0xFF50FF50
        }

        return colorByDoor[index] or 0xFF50FF50, 0xFF000000
    end

    local colorByDoor = {
        [1] = 0xFF0000B2,
        [2] = 0xFF992D00,
        [3] = style.successColor
    }

    return colorByDoor[index] or style.successColor, 0xFFDCD8D1
end

---Draws numbered door markers for the selected lift.
local function drawElevatorDoorHelpers()
    local context = resolveSelectedLiftDoorHelperContext()
    if not context then
        return
    end

    local layout, layoutKey = elevatorDoors.resolveLayout(context.lift.spawnData)
    if not layout then
        return
    end
    local layoutRotation = elevatorDoors.LAYOUT_ROTATIONS[layoutKey]

    local screen, drawList = projectedWireframe.beginOverlay("##wb-elevator-helper-overlay-wui")
    if not screen then
        return
    end

    for doorIndex = 1, 3 do
        local side = elevatorDoors.rotateSide(layout[doorIndex], layoutRotation)
        if side then
            local worldPoint = elevatorDoors.getMarkerWorldPosition(context.lift, side)
            if worldPoint then
                local markerColor, labelColor = getElevatorDoorMarkerThemeColors(doorIndex)
                projectedWireframe.drawWorldMarker(drawList, screen, worldPoint, {
                    color = markerColor,
                    labelColor = labelColor,
                    text = "Door " .. tostring(doorIndex),
                    radius = 6 * style.viewSize,
                    innerRadius = 3.2 * style.viewSize,
                    badgeOffsetY = -18 * style.viewSize,
                    fontRatio = 0.82
                })
            end
        end
    end

    projectedWireframe.endOverlay()
end

---Returns the selected sound system or speaker helper target.
---@return { spawnable: spawnable, isSystem: boolean }?
local function resolveSelectedSoundSystemContext()
    if not editor.spawnedUI then
        return nil
    end

    editor.spawnedUI.ensureCache()

    if #editor.spawnedUI.selectedPaths ~= 1 then
        return nil
    end

    local selectedRef = editor.spawnedUI.selectedPaths[1] and editor.spawnedUI.selectedPaths[1].ref or nil
    if not selectedRef or not utils.isA(selectedRef, "spawnableElement") then
        return nil
    end

    local spawnable = selectedRef.spawnable
    if not spawnable or spawnable.modulePath ~= "entity/device" then
        return nil
    end

    if not spawnable.isSpawned or not spawnable:isSpawned() then
        return nil
    end

    local className = tostring(spawnable.deviceClassName or "")
    if className == soundSystemData.SOUND_SYSTEM_CONTROLLER_CLASS then
        return spawnable.showSpeakerHelper == true
            and { spawnable = spawnable, isSystem = true }
            or nil
    end

    -- A selected speaker only draws its range.
    if className == soundSystemData.SPEAKER_CONTROLLER_CLASS then
        return spawnable.showSpeakerRangeSphere == true
            and { spawnable = spawnable, isSystem = false }
            or nil
    end

    return nil
end

---@param spawnable spawnable
---@return Vector4?
local function getSpawnablePosition(spawnable)
    local position = spawnable and spawnable.position or nil
    if not position then
        return nil
    end

    return Vector4.new(position.x, position.y, position.z, 0)
end

---Draws sound-system links, speaker badges, and enabled range previews.
local function drawSoundSystemHelpers()
    local context = resolveSelectedSoundSystemContext()
    if not context then
        return
    end

    local screen, drawList = projectedWireframe.beginOverlay("##wb-sound-system-helper-overlay-wui")
    if not screen then
        return
    end

    local wireframeColorStyle = settings.wireframeColorStyle or 1
    local highContrast = wireframeColorStyle == 2
    local linkColor = soundSystemData.getChainColor("system", highContrast)
    local rangeColor = soundSystemData.getChainColor("speaker", highContrast)
    local masterColor = soundSystemData.getChainColor("master", highContrast)
    local labelColor = highContrast and 0xFF000000 or 0xFFDCD8D1

    ---@param spawnable spawnable
    ---@param badge string?
    local function drawSpeaker(spawnable, badge)
        local speakerPosition = getSpawnablePosition(spawnable)
        if not speakerPosition then
            return
        end

        -- Read and draw the range only when its preview is enabled.
        if spawnable.showSpeakerRangeSphere == true then
            local setup = context.spawnable.getSpeakerSetup
                and select(1, context.spawnable:getSpeakerSetup(spawnable))
                or nil
            local range = setup and tonumber(setup.range) or nil

            if range and range > 0 then
                projectedWireframe.drawWorldCircle(drawList, screen, speakerPosition, range, {
                    color = rangeColor,
                    thickness = 1.5
                })
            end
        end

        if badge then
            projectedWireframe.drawWorldMarker(drawList, screen, speakerPosition, {
                color = rangeColor,
                labelColor = labelColor,
                text = badge,
                radius = 5 * style.viewSize,
                innerRadius = 2.8 * style.viewSize,
                badgeOffsetY = -16 * style.viewSize,
                fontRatio = 0.8
            })
        end
    end

    if not context.isSystem then
        drawSpeaker(context.spawnable, nil)
        projectedWireframe.endOverlay()
        return
    end

    local systemPosition = getSpawnablePosition(context.spawnable)
    local speakers = context.spawnable.getSpeakerEntries and context.spawnable:getSpeakerEntries() or {}

    for index, speakerEntry in ipairs(speakers) do
        local speakerSpawnable = speakerEntry.speakerSpawnable
        local speakerPosition = getSpawnablePosition(speakerSpawnable)

        if speakerPosition then
            if systemPosition then
                projectedWireframe.drawWorldLine(drawList, screen, systemPosition, speakerPosition, {
                    color = linkColor,
                    thickness = 1.5
                })
            end

            drawSpeaker(speakerSpawnable, tostring(index))
        end
    end

    local masters = context.spawnable.getSoundSystemMasters and context.spawnable:getSoundSystemMasters() or {}

    for _, masterEntry in ipairs(masters) do
        local masterPosition = getSpawnablePosition(masterEntry.masterSpawnable)

        if masterPosition then
            if systemPosition then
                projectedWireframe.drawWorldLine(drawList, screen, systemPosition, masterPosition, {
                    color = masterColor,
                    thickness = 1.5
                })
            end

            local masterName = masterEntry.masterElement and tostring(masterEntry.masterElement.name or "") or ""
            projectedWireframe.drawWorldMarker(drawList, screen, masterPosition, {
                color = masterColor,
                labelColor = labelColor,
                text = masterName ~= "" and masterName or tostring(masterEntry.label or "Master"),
                radius = 5 * style.viewSize,
                innerRadius = 2.8 * style.viewSize,
                badgeOffsetY = -16 * style.viewSize,
                fontRatio = 0.8
            })
        end
    end

    if systemPosition then
        projectedWireframe.drawWorldMarker(drawList, screen, systemPosition, {
            color = linkColor,
            labelColor = labelColor,
            text = string.format("Sound System (%d)", #speakers),
            radius = 6 * style.viewSize,
            innerRadius = 3.2 * style.viewSize,
            badgeOffsetY = -18 * style.viewSize,
            fontRatio = 0.82
        })
    end

    projectedWireframe.endOverlay()
end

---Handles Ctrl+drag box selection in the viewport and draws selection rectangle.
function editor.handleBoxSelect()
    if not editor.active then return end

    local x, y = ImGui.GetMousePos()
    local ctrlDown = ImGui.IsKeyDown(ImGuiKey.LeftCtrl) or ImGui.IsKeyDown(ImGuiKey.RightCtrl)
    -- Ignore widget drags that continue over the viewport.
    local handleCaptured = editor.handleCapture.hovered or editor.handleCapture.dragging
    if ctrlDown and ImGui.IsMouseDragging(0, style.draggingThreshold) and not editor.boxSelectActive and input.context.viewport.hovered and not input.isUIInputActive() and not handleCaptured then
        editor.boxSelectActive = true
        editor.boxSelectStart = { x = x, y = y }
        editor.spawnedUI.unselectAll()
    elseif not ImGui.IsMouseDragging(0, style.draggingThreshold) and editor.boxSelectActive then
        editor.boxSelectActive = false

        local width, height = GetDisplayResolution()
        local min = { x = math.min(editor.boxSelectStart.x, x), y = math.min(editor.boxSelectStart.y, y) }
        local max = { x = math.max(editor.boxSelectStart.x, x), y = math.max(editor.boxSelectStart.y, y) }

        for _, element in pairs(editor.spawnedUI.paths) do
            if element.ref.visible and not element.ref.hiddenByParent and not element.ref:isLocked() and utils.isA(element.ref, "spawnableElement") then
                local inside = true
                for _, corner in pairs(calculateSpawnableCorners(element.ref.spawnable)) do
                    local xCorner, yCorner = editor.camera.worldToScreen(corner)
                    xCorner, yCorner = (xCorner + 1) * width / 2, (- yCorner + 1) * height / 2

                    if xCorner < min.x or xCorner > max.x or yCorner < min.y or yCorner > max.y then
                        inside = false
                        break
                    end
                end

                if inside then
                    element.ref:setSelected(true)
                end
            end
        end
    end

    if editor.boxSelectActive then
        ImGui.SetNextWindowPos(math.min(editor.boxSelectStart.x, x), math.min(editor.boxSelectStart.y, y), ImGuiCond.Always)
        ImGui.SetNextWindowSize(math.abs(x - editor.boxSelectStart.x), math.abs(y - editor.boxSelectStart.y))

        ImGui.PushStyleVar(ImGuiStyleVar.WindowMinSize, 0, 0)
        ImGui.PushStyleColor(ImGuiCol.WindowBg, 0, 0, 0, 0.1)
        editor.boxSelectActive = ImGui.Begin("##wb-box-select-wui", ImGuiWindowFlags.NoResize + ImGuiWindowFlags.NoMove + ImGuiWindowFlags.NoTitleBar + ImGuiWindowFlags.NoCollapse)
        ImGui.PopStyleColor()
        ImGui.PopStyleVar()
    end
end

---Returns whether a viewport interaction still needs updates over the UI.
---@return boolean active
function editor.hasActiveViewportInteraction()
    return editor.currentAxis ~= "none"
        or editor.handleCapture.dragging == true
        or editor.grab == true
        or editor.rotate == true
        or editor.scale == true
        or editor.boxSelectActive == true
end

---Per-frame editor update/draw entrypoint invoked from the main draw loop.
function editor.onDraw()
    editor.frame = editor.frame + 1

    if editor.spawnedUI and editor.spawnedUI.updateModifierState then
        editor.spawnedUI.updateModifierState()
    end

    if editor.camera then
        editor.camera.update()
    end

    drawHoveredGroupBounds()
    drawSpawnableStreamingRanges()
    drawSpawnableViewportOverlays()
    drawRingWedge()
    drawElevatorDoorHelpers()
    drawSoundSystemHelpers()
    editor.updateArrowScale()

    local selected = editor.getSelected()
    if selected and utils.isA(selected, "componentTransform") then
        selected:updateGizmo(editor.currentAxis == "none")
    end

    if editor.active then
        if editor.isBrushActive() then
            -- Keep brush overlays (hidden-dot markers) visible even when hovering WB UI.
            editor.updateBrush()
        elseif input.context.viewport.hovered or editor.hasActiveViewportInteraction() then
            editor.checkArrow()
            editor.updateDrag()
            editor.drawDepthSelect()
            editor.handleBoxSelect()
        end
    end
end

---Temporarily suspends or resumes editor mode when overlay visibility changes.
---@param state boolean? Desired suspend state (`true` resumes editor if it was suspended).
function editor.suspend(state)
    if editor.active and not state and not editor.suspendState then
        editor.suspendState = true
        editor.toggle(false)
    elseif not editor.active and state and editor.suspendState then
        editor.suspendState = false
        editor.toggle(true)
    end
end

---@param distanceSquared number
local function setLoadingScreenDistance(distanceSquared)
    if not GameOptions or not GameOptions.SetFloat then return end
    GameOptions.SetFloat("World", "StreamingTeleportMagSq", distanceSquared)
end

---Turns teleport loading screens back on now if leaving editor mode still has that pending.
function editor.flushLoadingScreenRestore()
    if not loadingScreenTimer then return end

    Cron.Halt(loadingScreenTimer)
    loadingScreenTimer = nil
    setLoadingScreenDistance(LOADING_SCREEN_DISTANCE_DEFAULT)
end

---Turns teleport loading screens back on once the teleport back to the player position is over.
local function scheduleLoadingScreenRestore()
    loadingScreenTimer = Cron.After(LOADING_SCREEN_RESTORE_DELAY, function ()
        loadingScreenTimer = Cron.AfterTicks(LOADING_SCREEN_RESTORE_FRAMES, editor.flushLoadingScreenRestore)
    end)
end

---Toggles editor mode and applies related side effects (camera, freefly, player modifiers).
---@param state boolean? Desired editor active state.
function editor.toggle(state)
    local wasEditorEnabled = editor.active == true
    local editorEnabled = state == true
    local freefly = GetMod("freefly")

    if freefly then
        if editorEnabled and freefly.runtimeData.active then
            freefly.runtimeData.active = false
            freefly.logic.toggleFlight(freefly, freefly.runtimeData.active)
            editor.freeflyWasActive = true
        elseif not editorEnabled and editor.freeflyWasActive then
            freefly.runtimeData.active = true
            freefly.logic.toggleFlight(freefly, freefly.runtimeData.active)
            editor.freeflyWasActive = false
        end
    end

    editor.active = editorEnabled
    editor.camera.toggle(editorEnabled)
    editor.baseUI.loadTabSize = true

    local ws = GetMod("WindowSwitcher")
    if ws and ws.SetTaskbarVisible then
        ws.SetTaskbarVisible("entSpawner", not editorEnabled)
    end

    if editorEnabled ~= wasEditorEnabled then
        editor.flushLoadingScreenRestore()
        if editorEnabled then
            setLoadingScreenDistance(LOADING_SCREEN_DISTANCE_OFF)
        else
            scheduleLoadingScreenRestore()
        end
    end

    if not editorEnabled then
        editor.setBrushActive(false)
        if editor.clearBrushSourceGroup then
            editor.clearBrushSourceGroup()
        end
        editor.baseUI.restoreWindowPosition = true
        editor.removeHighlight(false)
        editor.resetArrowScale()
        editor.currentAxis = "none"
        editor.hoveredArrow = "none"
        editor.grab = false
        Game.GetStatsSystem():RemoveModifier(GetPlayer():GetEntityID(), RPGManager.CreateStatModifier(gamedataStatType.KnockdownImmunity, gameStatModifierType.Additive, 1))
        Game.GetStatsSystem():RemoveModifier(GetPlayer():GetEntityID(), RPGManager.CreateStatModifier(gamedataStatType.CanBreatheUnderwater, gameStatModifierType.Additive, 1))
    else
        Game.GetStatsSystem():AddModifier(GetPlayer():GetEntityID(), RPGManager.CreateStatModifier(gamedataStatType.KnockdownImmunity, gameStatModifierType.Additive, 1))
        Game.GetStatsSystem():AddModifier(GetPlayer():GetEntityID(), RPGManager.CreateStatModifier(gamedataStatType.CanBreatheUnderwater, gameStatModifierType.Additive, 1))
        if settings.outlineSelected and selectedVisualizersEnabled() then
            editor.addHighlightToSelected()
        end
    end
end

return editor
