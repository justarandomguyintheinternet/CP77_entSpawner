local style = require("modules/ui/style")
local utils = require("modules/utils/core/utils")
local builder = require("modules/utils/game/entityBuilder")
local componentUI = require("modules/utils/ui/componentUI")
local chunkMaskUI = require("modules/utils/ui/chunkMaskUI")
local history = require("modules/utils/project/history")

---The styled panels for entity components in Entity Instance Data, registered with componentUI.
---Each panel styles some fields; componentUI draws the rest under "Other".
local componentPanels = {}

---Mesh appearance as a dropdown of the appearances the mesh has; the text field until they are loaded.
local function drawMeshAppearance(entity, componentID, component, componentChanges, max)
    local path = { "meshAppearance", "$value" }
    local meshPath = tostring(componentUI.getValue(component, componentChanges, { "mesh", "DepotPath", "$value" }) or "")
    local apps = (meshPath ~= "" and meshPath ~= "0") and builder.getMeshAppearances(meshPath, meshPath) or nil

    -- An empty list (no such mesh, or none listed) keeps the text field too.
    if not apps or #apps == 0 then
        entity:drawComponentPropertyRow(componentID, component, componentChanges, "meshAppearance", max - ImGui.GetCursorPosX() - ImGui.GetStyle().ItemSpacing.x)
        return
    end

    local current = tostring(componentUI.getValue(component, componentChanges, path) or "")
    local options = utils.deepcopy(apps)
    if utils.indexValue(options, current) < 1 then
        table.insert(options, 1, current)
    end

    local modified = componentUI.isPathModified(component, componentChanges, path)
    componentUI.drawLabelRow("Appearance", max, modified)

    style.pushStyleColor(modified, ImGuiCol.Text, style.regularColor)
    local selected, changed = style.trackedCombo(
        entity.object,
        componentUI.getWidgetID(componentID, path),
        utils.indexValue(options, current) - 1,
        options,
        200,
        { tooltip = "Appearances of the mesh" }
    )
    entity:drawResetProp(componentID, path, "CName")
    style.popStyleColor(modified)

    if changed then
        entity:updatePropValue(componentID, path, options[selected + 1])
    end
end

---Chunk mask as a chunk selector, labelled with the materials of the mesh's chunks once it is loaded.
local function drawChunkMask(entity, componentID, component, componentChanges, max)
    local path = { "chunkMask" }
    local modified = componentUI.isPathModified(component, componentChanges, path)
    componentUI.drawLabelRow("chunkMask", max, modified)

    style.pushStyleColor(modified, ImGuiCol.Text, style.regularColor)
    local value = chunkMaskUI.draw(
        componentUI.getWidgetID(componentID, path),
        componentUI.getValue(component, componentChanges, path),
        chunkMaskUI.getChunkMaterials(component, componentChanges),
        200
    )
    entity:drawResetProp(componentID, path, "Uint64")
    style.popStyleColor(modified)

    if value then
        history.addAction(history.getElementChange(entity.object))
        entity:updatePropValue(componentID, path, value)
    end
end

local meshPanel = componentUI.dataPanel({
    sections = {
        {
            rows = {
                { path = { "mesh" }, kind = "property" },
                { path = { "meshAppearance" }, label = "Appearance", kind = "custom", draw = drawMeshAppearance },
                { path = { "chunkMask" }, label = "chunkMask", kind = "custom", draw = drawChunkMask },
                { path = { "isEnabled" }, label = "Enabled", kind = "bool" }
            }
        },
        {
            title = "Shadows",
            rows = {
                { path = { "castShadows" }, label = "Shadows", kind = "enum", enum = "shadowsShadowCastingMode" },
                { path = { "castLocalShadows" }, label = "Local Shadows", kind = "enum", enum = "shadowsShadowCastingMode" },
                { path = { "castRayTracedGlobalShadows" }, label = "RT Global Shadows", kind = "enum", enum = "shadowsShadowCastingMode" },
                { path = { "castRayTracedLocalShadows" }, label = "RT Local Shadows", kind = "enum", enum = "shadowsShadowCastingMode" }
            }
        },
        {
            title = "Rendering",
            rows = {
                { path = { "autoHideDistance" }, label = "Auto Hide Distance", kind = "float", opts = { step = 0.05, min = 0, maxValue = 9999, format = "%.1f", width = 90 } },
                { path = { "LODMode" }, label = "LOD Mode", kind = "enum", enum = "entMeshComponentLODMode" },
                { path = { "forceLODLevel" }, kind = "property" },
                { path = { "renderingPlane" }, label = "Rendering Plane", kind = "enum", enum = "ERenderingPlane" },
                { path = { "objectTypeID" }, label = "Object Type", kind = "enum", enum = "ERenderObjectType" },
                { path = { "motionBlurScale" }, label = "Motion Blur Scale", kind = "float", opts = { step = 0.01, min = 0, maxValue = 9999, format = "%.2f", width = 90 } }
            }
        },
        {
            title = "Navigation",
            rows = {
                { path = { "overrideMeshNavigationImpact" }, label = "Override Navigation Impact", kind = "bool" },
                { path = { "navigationImpact" }, kind = "property" }
            }
        }
    }
})

local soundPanel = componentUI.dataPanel({
    sections = {
        {
            rows = {
                { path = { "audioName" }, kind = "property" },
                { path = { "maxPlayDistance" }, label = "Max Play Distance", kind = "float", radiusPreview = true, opts = { step = 0.1, min = 0, maxValue = 9999, format = "%.1fm", width = 90 } },
                { path = { "streamingDistance" }, label = "Streaming Distance", kind = "float", opts = { step = 0.1, min = 0, maxValue = 9999, format = "%.1fm", width = 90 } }
            }
        },
        {
            title = "Occlusion",
            rows = {
                { path = { "applyObstruction" }, label = "Obstruction", kind = "bool" },
                { path = { "applyAcousticOcclusion" }, label = "Acoustic Occlusion", kind = "bool" },
                { path = { "applyAcousticRepositioning" }, label = "Acoustic Repositioning", kind = "bool" },
                { path = { "obstructionChangeTime" }, label = "Obstruction Change Time", kind = "float", opts = { step = 0.01, min = 0, maxValue = 9999, format = "%.2fs", width = 90 } }
            }
        },
        {
            title = "Voice",
            rows = {
                { path = { "voEventOverride" }, kind = "property" },
                { path = { "minVocalizationRepeatTime" }, label = "Min. Vocalization Repeat", kind = "float", opts = { step = 0.1, min = 0, maxValue = 9999, format = "%.1fs", width = 90 } }
            }
        }
    }
})

local emitterPanel = componentUI.dataPanel({
    sections = {
        {
            rows = {
                { path = { "EmitterName" }, kind = "property" },
                { path = { "EmitterType" }, label = "Emitter Type", kind = "enum", enum = "audioEntityEmitterContextType", opts = { width = 175 } },
                { path = { "emitterMetadataName" }, kind = "property" },
                { path = { "updateDistance" }, label = "Update Distance", kind = "float", opts = { step = 0.1, min = 0, maxValue = 9999, format = "%.1fm", width = 90 } }
            }
        },
        {
            title = "Events",
            rows = {
                { path = { "OnAttach" }, kind = "property" },
                { path = { "OnDetach" }, kind = "property" }
            }
        }
    }
})

local INTERACTION_ROOT_TOOLTIP = "Moves the interaction area away from the component, in meters."

---interactionRootOffset as X/Y/Z drags that move the root helper while dragged, with its helper toggle.
local function drawInteractionRootOffset(entity, componentID, component, componentChanges, max)
    local axes = { "X", "Y", "Z" }
    local modified = false
    for _, axis in ipairs(axes) do
        local path = { "interactionRootOffset", axis }
        modified = modified or entity:getComponentPendingValue(componentID, path) ~= nil or componentUI.isPathModified(component, componentChanges, path)
    end

    componentUI.drawLabelRow("Root Offset", max, modified)

    style.pushStyleColor(modified, ImGuiCol.Text, style.regularColor)
    for index, axis in ipairs(axes) do
        local path = { "interactionRootOffset", axis }
        if index > 1 then ImGui.SameLine() end

        local value = tonumber(entity:getComponentDisplayValue(componentID, component, componentChanges, path)) or 0
        local newValue, changed, finished = style.trackedDragFloat(entity.object, componentUI.getWidgetID(componentID, path), value, 0.01, -100, 100, "%.2f " .. axis, 60)
        style.tooltip(INTERACTION_ROOT_TOOLTIP)

        if changed then
            entity:setComponentPendingValue(componentID, path, newValue)
        end
        if finished then
            local finalValue = changed and newValue or entity:getComponentPendingValue(componentID, path)
            if finalValue ~= nil then
                entity:commitComponentValue(componentID, path, finalValue)
            end
        end
    end
    entity:drawResetProp(componentID, { "interactionRootOffset" }, "Vector3")
    style.popStyleColor(modified)

    entity:drawComponentShapeToggle(componentID, component, "Show the interaction root", "Hide the interaction root")
end

local interactionPanel = componentUI.dataPanel({
    sections = {
        {
            rows = {
                { path = { "definitionResource" }, kind = "property" },
                { path = { "interactionRootOffset" }, label = "Root Offset", kind = "custom", draw = drawInteractionRootOffset },
                { path = { "layerOverrides" }, kind = "property" },
                { path = { "isEnabled" }, label = "Enabled", kind = "bool" }
            }
        }
    }
})

local function isObjectTypeMode(component, componentChanges)
    return componentUI.getValue(component, componentChanges, { "decalRenderMode" }) == "DRM_ObjectType"
end

local decalPanel = componentUI.dataPanel({
    sections = {
        {
            rows = {
                { path = { "material" }, kind = "property" },
                { path = { "isEnabled" }, label = "Enabled", kind = "bool" },
                { path = { "alpha" }, label = "Alpha", kind = "float", opts = { step = 0.01, min = 0, maxValue = 100, format = "%.2f", width = 85 } },
                { path = { "verticalFlip" }, label = "Vertical Flip", kind = "bool" },
                { path = { "horizontalFlip" }, label = "Horizontal Flip", kind = "bool" },
                { path = { "isStretchingEnabled" }, label = "Stretching Enabled", kind = "bool", opts = { tooltip = "If enabled, the decal will stretch to fit the surface it is projected onto." } },
                { path = { "autoHideDistance" }, label = "Auto Hide Distance", kind = "float", opts = { step = 0.05, min = 0, maxValue = 9999, format = "%.2f", width = 85 } },
                { path = { "orderNo" }, kind = "property" },
                { path = { "normalThreshold" }, label = "Normal Threshold", kind = "float", opts = { step = 0.05, min = 0, maxValue = 90, format = "%.2f", width = 85, tooltip = "Maximum angle, in degrees, between the decal and a surface for it to project onto it." } },
                { path = { "roughnessScale" }, label = "Roughness Scale", kind = "float", opts = { step = 0.01, min = 0, maxValue = 100, format = "%.2f", width = 85, tooltip = "Multiplier applied to the roughness of the surface underneath the decal." } },
                { path = { "decalRenderMode" }, label = "Render Mode", kind = "enum", enum = "EDecalRenderMode", opts = { tooltip = "Which surfaces the decal draws on.\nDRM_AllStatic: world geometry such as ground, walls and props.\nDRM_ObjectType: only meshes of the type set in Surface Type, such as Road, Vehicle or Character.\nDRM_AllDynamic: entities such as vehicles and bodies.\nDRM_All: almost unused in vanilla, and did not draw in testing." } },
                { path = { "surfaceType" }, label = "Surface Type", kind = "enum", enum = "ERenderObjectType", visible = isObjectTypeMode, opts = { tooltip = "The decal draws only on meshes whose render object type matches this.\nThe type is set in the .mesh file: vehicles are ROT_Vehicle, characters ROT_Character, most world meshes ROT_Static." } }
            }
        }
    }
})

---Registers every panel. Lights come from lightComponentUI, installed on the entity class.
function componentPanels.register()
    componentUI.registerPanel({ "entLightComponent" }, function(entity, componentID, component, propertySearch)
        entity:drawLightComponentInstanceData(componentID, component, propertySearch)
    end)
    componentUI.registerPanel({ "entMeshComponent", "entSkinnedMeshComponent", "entPhysicalDestructionComponent" }, meshPanel)
    componentUI.registerPanel({ "entDecalComponent" }, decalPanel)
    componentUI.registerPanel({ "gameaudioSoundComponentBase" }, soundPanel)
    componentUI.registerPanel({ "gameAudioEmitterComponent" }, emitterPanel)
    componentUI.registerPanel({ "gameinteractionsComponent" }, interactionPanel)
end

return componentPanels
