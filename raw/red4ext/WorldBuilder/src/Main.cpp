// WorldBuilderTools - native helpers for the World Builder (entSpawner) CET mod.
//
// - WBSetSplinePoints: writes `SplinePoint.tangents`, which CET cannot.
// - WBSetWorkspotAnimation: retargets a preview workspot to one animset clip; CET corrupts the
//   `loadingHandles` resource tokens when it writes them.
//
// `SplinePoint.tangents` is a CArrayFixedSize<Vector3> = Red::ERTTIType::StaticArray. CET's Lua
// converter has a case for ERTTIType::Array only, so from Lua the getter yields nothing and the
// setter is a silent no-op - a spline written from Lua ends up with zero tangents, and the NPC
// walking it goes straight between control points.
//
// Rather than marshal a SplinePoint across the boundary (its base is not IScriptable, so how CET
// would pass it is unclear), this takes the `Spline` HANDLE plus flat arrays and builds every
// point natively. Handles and array<Vector3> are both types CET marshals reliably.

#include <RED4ext/RED4ext.hpp>

namespace
{
constexpr auto PluginName = L"WorldBuilderTools";
constexpr auto PluginAuthor = L"Akiway";

// Cached at PostRegisterTypes; all belong to types the game always has.
RED4ext::CClass* s_splineCls = nullptr;
RED4ext::CClass* s_pointCls = nullptr;
RED4ext::CProperty* s_pointsProp = nullptr;
RED4ext::CProperty* s_positionProp = nullptr;
RED4ext::CProperty* s_tangentsProp = nullptr;
RED4ext::CProperty* s_automaticProp = nullptr;
RED4ext::CProperty* s_continuousProp = nullptr;
RED4ext::CProperty* s_idProp = nullptr;

bool s_ready = false;

RED4ext::CProperty* FindProperty(RED4ext::CClass* aClass, RED4ext::CName aName)
{
    if (!aClass)
    {
        return nullptr;
    }

    for (uint32_t i = 0; i < aClass->props.size(); ++i)
    {
        if (aClass->props[i]->name == aName)
        {
            return aClass->props[i];
        }
    }

    return nullptr;
}

void ResolveTypes()
{
    auto* rtti = RED4ext::CRTTISystem::Get();
    if (!rtti)
    {
        return;
    }

    s_splineCls = rtti->GetClass("Spline");
    s_pointCls = rtti->GetClass("SplinePoint");

    s_pointsProp = FindProperty(s_splineCls, "points");
    s_positionProp = FindProperty(s_pointCls, "position");
    s_tangentsProp = FindProperty(s_pointCls, "tangents");
    s_automaticProp = FindProperty(s_pointCls, "automaticTangents");
    s_continuousProp = FindProperty(s_pointCls, "continuousTangents");
    s_idProp = FindProperty(s_pointCls, "id");

    s_ready = s_splineCls && s_pointCls && s_pointsProp && s_positionProp && s_tangentsProp;
}

/// Writes both tangents of one SplinePoint. GetElement is used rather than raw pointer arithmetic
/// so the engine's own idea of element stride applies.
bool WriteTangents(void* aPoint, const RED4ext::Vector3& aIn, const RED4ext::Vector3& aOut)
{
    auto* arrayType = reinterpret_cast<RED4ext::CRTTIBaseArrayType*>(s_tangentsProp->type);
    if (!arrayType)
    {
        return false;
    }

    void* storage = s_tangentsProp->GetValuePtr<void>(aPoint);
    if (!storage)
    {
        return false;
    }

    // The fixed array is 2 wide: [0] = tangentIn, [1] = tangentOut, matching what the exporter
    // writes into a cooked worldSplineNode.
    if (arrayType->GetLength(storage) < 2)
    {
        return false;
    }

    auto* slotIn = reinterpret_cast<RED4ext::Vector3*>(arrayType->GetElement(storage, 0));
    auto* slotOut = reinterpret_cast<RED4ext::Vector3*>(arrayType->GetElement(storage, 1));
    if (!slotIn || !slotOut)
    {
        return false;
    }

    *slotIn = aIn;
    *slotOut = aOut;
    return true;
}

/// WBSetSplinePoints(spline, positions, tangentsIn, tangentsOut, automatic) -> Bool
///
/// Replaces the whole point list of `spline`. Positions are node-local, exactly as they are
/// written into a cooked sector. `automatic` may be shorter than `positions`; missing entries
/// default to false, meaning the supplied tangents are authoritative.
void SetSplinePoints(RED4ext::IScriptable* aContext, RED4ext::CStackFrame* aFrame, bool* aOut,
                     const RED4ext::rtti::IType* a4)
{
    RED4EXT_UNUSED_PARAMETER(aContext);
    RED4EXT_UNUSED_PARAMETER(a4);

    RED4ext::Handle<RED4ext::ISerializable> spline;
    RED4ext::DynArray<RED4ext::Vector3> positions;
    RED4ext::DynArray<RED4ext::Vector3> tangentsIn;
    RED4ext::DynArray<RED4ext::Vector3> tangentsOut;
    RED4ext::DynArray<bool> automatic;

    RED4ext::GetParameter(aFrame, &spline);
    RED4ext::GetParameter(aFrame, &positions);
    RED4ext::GetParameter(aFrame, &tangentsIn);
    RED4ext::GetParameter(aFrame, &tangentsOut);
    RED4ext::GetParameter(aFrame, &automatic);
    aFrame->code++; // ParamEnd

    if (aOut)
    {
        *aOut = false;
    }

    if (!s_ready || !spline.instance || positions.size() == 0)
    {
        return;
    }

    // Guard rather than trust: a caller passing a non-Spline handle would otherwise corrupt memory.
    if (!spline.instance->GetNativeType()->IsA(s_splineCls))
    {
        return;
    }

    auto* pointsArrayType = reinterpret_cast<RED4ext::CRTTIBaseArrayType*>(s_pointsProp->type);
    void* pointsStorage = s_pointsProp->GetValuePtr<void>(spline.instance);
    if (!pointsArrayType || !pointsStorage)
    {
        return;
    }

    const uint32_t count = positions.size();
    if (!pointsArrayType->Resize(pointsStorage, count))
    {
        return;
    }

    const RED4ext::Vector3 zero{};

    for (uint32_t i = 0; i < count; ++i)
    {
        void* point = pointsArrayType->GetElement(pointsStorage, i);
        if (!point)
        {
            return;
        }

        s_positionProp->SetValue<RED4ext::Vector3>(point, positions[i]);

        const auto& tangentIn = i < tangentsIn.size() ? tangentsIn[i] : zero;
        const auto& tangentOut = i < tangentsOut.size() ? tangentsOut[i] : zero;
        if (!WriteTangents(point, tangentIn, tangentOut))
        {
            return;
        }

        const bool isAutomatic = i < automatic.size() ? automatic[i] : false;
        if (s_automaticProp)
        {
            s_automaticProp->SetValue<bool>(point, isAutomatic);
        }
        if (s_continuousProp)
        {
            s_continuousProp->SetValue<bool>(point, true);
        }
        if (s_idProp)
        {
            s_idProp->SetValue<uint32_t>(point, i);
        }
    }

    if (aOut)
    {
        *aOut = true;
    }
}

// Workspot retargeting types, resolved at PostRegisterTypes.
struct WorkspotTypes
{
    RED4ext::CClass* resource = nullptr;
    RED4ext::CProperty* tree = nullptr;
    RED4ext::CClass* treeCls = nullptr;
    RED4ext::CProperty* finalAnimsets = nullptr;
    RED4ext::CProperty* rootEntry = nullptr;
    RED4ext::CClass* animsetEntry = nullptr;
    RED4ext::CProperty* rig = nullptr;
    RED4ext::CProperty* animations = nullptr;
    RED4ext::CProperty* loadingHandles = nullptr;
    RED4ext::CClass* setup = nullptr;
    RED4ext::CProperty* cinematics = nullptr;
    RED4ext::CProperty* gameplay = nullptr;
    RED4ext::CProperty* hash = nullptr;
    RED4ext::CClass* setupEntry = nullptr;
    RED4ext::CProperty* animSet = nullptr;
    RED4ext::CProperty* priority = nullptr;
    RED4ext::CClass* container = nullptr;
    RED4ext::CProperty* list = nullptr;
    RED4ext::CProperty* idleAnim = nullptr;
    RED4ext::CClass* sequence = nullptr;
    RED4ext::CProperty* loop = nullptr;
    RED4ext::CProperty* previousLoop = nullptr;
    RED4ext::CClass* clip = nullptr;
    RED4ext::CProperty* animName = nullptr;
    bool ready = false;
};

WorkspotTypes s_ws;

void ResolveWorkspotTypes()
{
    auto* rtti = RED4ext::CRTTISystem::Get();
    if (!rtti)
    {
        return;
    }

    auto prop = [](RED4ext::CClass* aClass, const char* aName) -> RED4ext::CProperty*
    { return aClass ? aClass->GetProperty(aName) : nullptr; };

    s_ws.resource = rtti->GetClass("workWorkspotResource");
    s_ws.tree = prop(s_ws.resource, "workspotTree");
    s_ws.treeCls = rtti->GetClass("workWorkspotTree");
    s_ws.finalAnimsets = prop(s_ws.treeCls, "finalAnimsets");
    s_ws.rootEntry = prop(s_ws.treeCls, "rootEntry");
    s_ws.animsetEntry = rtti->GetClass("workWorkspotAnimsetEntry");
    s_ws.rig = prop(s_ws.animsetEntry, "rig");
    s_ws.animations = prop(s_ws.animsetEntry, "animations");
    s_ws.loadingHandles = prop(s_ws.animsetEntry, "loadingHandles");
    s_ws.setup = rtti->GetClass("animAnimSetup");
    s_ws.cinematics = prop(s_ws.setup, "cinematics");
    s_ws.gameplay = prop(s_ws.setup, "gameplay");
    s_ws.hash = prop(s_ws.setup, "hash");
    s_ws.setupEntry = rtti->GetClass("animAnimSetupEntry");
    s_ws.animSet = prop(s_ws.setupEntry, "animSet");
    s_ws.priority = prop(s_ws.setupEntry, "priority");
    s_ws.container = rtti->GetClass("workIContainerEntry");
    s_ws.list = prop(s_ws.container, "list");
    s_ws.idleAnim = prop(s_ws.container, "idleAnim");
    s_ws.sequence = rtti->GetClass("workSequence");
    s_ws.loop = prop(s_ws.sequence, "loopInfinitely");
    s_ws.previousLoop = prop(s_ws.sequence, "previousLoopInfinitely");
    s_ws.clip = rtti->GetClass("workAnimClip");
    s_ws.animName = prop(s_ws.clip, "animName");

    s_ws.ready = s_ws.tree && s_ws.finalAnimsets && s_ws.rootEntry && s_ws.rig && s_ws.animations &&
                 s_ws.loadingHandles && s_ws.cinematics && s_ws.gameplay && s_ws.hash && s_ws.animSet &&
                 s_ws.priority && s_ws.list && s_ws.idleAnim && s_ws.sequence && s_ws.loop && s_ws.clip &&
                 s_ws.animName;

    // RebuildLoadingToken writes at entry +0x48, right after loadingHandles: check the layout it was read from.
    s_ws.ready = s_ws.ready && s_ws.animsetEntry && s_ws.animsetEntry->GetSize() == 0x78 &&
                 s_ws.animations->valueOffset == 0x10 && s_ws.loadingHandles->valueOffset == 0x38;
}

RED4ext::CRTTIBaseArrayType* ArrayType(RED4ext::CProperty* aProp)
{
    return reinterpret_cast<RED4ext::CRTTIBaseArrayType*>(aProp->type);
}

/// Empties then resizes an array; checks the length, since Resize does not report success reliably.
bool ResetArray(RED4ext::CRTTIBaseArrayType* aType, void* aStorage, uint32_t aSize)
{
    aType->Resize(aStorage, 0);
    aType->Resize(aStorage, aSize);
    return aType->GetLength(aStorage) == aSize;
}

/// Finds the first workAnimClip under `aEntry` and the container holding it.
bool FindClip(RED4ext::ISerializable* aEntry, RED4ext::ISerializable*& aClip, RED4ext::ISerializable*& aParent,
              int aDepth = 0)
{
    if (!aEntry || aDepth > 16 || !aEntry->GetNativeType()->IsA(s_ws.container))
    {
        return false;
    }

    auto* listType = ArrayType(s_ws.list);
    void* listStorage = s_ws.list->GetValuePtr<void>(aEntry);
    const uint32_t count = listType->GetLength(listStorage);

    for (uint32_t i = 0; i < count; ++i)
    {
        auto* child = reinterpret_cast<RED4ext::Handle<RED4ext::ISerializable>*>(listType->GetElement(listStorage, i));
        if (!child || !child->instance)
        {
            continue;
        }

        if (child->instance->GetNativeType()->IsA(s_ws.clip))
        {
            aClip = child->instance;
            aParent = aEntry;
            return true;
        }

        if (FindClip(child->instance, aClip, aParent, aDepth + 1))
        {
            return true;
        }
    }

    return false;
}

// Engine functions WorkspotResource / WorkspotTree::OnPostLoad call to fill the hidden parts of each
// finalAnimsets entry (game addresses.json + disassembly, game 3.0.88.65183 = patch 2.51). Resolved by RVA and
// refused when the first bytes are not the expected prologue.
struct EngineFunction
{
    uintptr_t rva;
    uint8_t prologue[16];
};

// work::WorkspotTree::BakeStreaMingContexts(): AnimStreamingContext pointers at entry +0x58 / +0x68 and tree +0x108.
constexpr EngineFunction BakeStreamingContextsFn = {
    0x1D22D00, {0x40, 0x55, 0x53, 0x56, 0x57, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57, 0x48, 0x8D, 0xAC, 0x24, 0x60}};
// Unnamed: builds the AnimSetCollectionLoadingToken of an animAnimSetup (stored at entry +0x48). It is the call
// inside WorkspotResource::OnPostLoad's finalAnimsets loop, (out, entry + 0x10, false, false).
constexpr EngineFunction CreateLoadingTokenFn = {
    0x85CF70, {0x48, 0x89, 0x5C, 0x24, 0x18, 0x55, 0x56, 0x57, 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57}};
// SharedStorage<AnimSetCollectionLoadingToken>::operator=(&&) and ~SharedStorage().
constexpr EngineFunction AssignLoadingTokenFn = {
    0x1840160, {0x48, 0x89, 0x74, 0x24, 0x18, 0x57, 0x48, 0x83, 0xEC, 0x40, 0x33, 0xF6, 0x48, 0x8D, 0x44, 0x24}};
constexpr EngineFunction ReleaseLoadingTokenFn = {
    0x85F260, {0x40, 0x53, 0x48, 0x83, 0xEC, 0x40, 0x48, 0x8B, 0xD9, 0xE8, 0x72, 0x2E, 0xA4, 0xFF, 0x84, 0xC0}};

constexpr uintptr_t LoadingTokenOffset = 0x48;

/// Address of an engine function, or nullptr when its prologue does not match (other game build).
void* ResolveEngineFunction(const EngineFunction& aFunction)
{
    auto* address = reinterpret_cast<uint8_t*>(GetModuleHandleW(nullptr)) + aFunction.rva;
    for (size_t i = 0; i < sizeof(aFunction.prologue); ++i)
    {
        if (address[i] != aFunction.prologue[i])
        {
            return nullptr;
        }
    }
    return address;
}

struct EngineFunctions
{
    void (*bakeStreamingContexts)(RED4ext::ISerializable*) = nullptr;
    void* (*createLoadingToken)(void* aOut, void* aSetup, bool, bool) = nullptr;
    void* (*assignLoadingToken)(void* aSelf, void* aOther) = nullptr;
    void (*releaseLoadingToken)(void* aSelf) = nullptr;
    bool ready = false;
};

const EngineFunctions& GetEngineFunctions()
{
    static EngineFunctions functions = []()
    {
        EngineFunctions out;
        out.bakeStreamingContexts =
            reinterpret_cast<decltype(out.bakeStreamingContexts)>(ResolveEngineFunction(BakeStreamingContextsFn));
        out.createLoadingToken =
            reinterpret_cast<decltype(out.createLoadingToken)>(ResolveEngineFunction(CreateLoadingTokenFn));
        out.assignLoadingToken =
            reinterpret_cast<decltype(out.assignLoadingToken)>(ResolveEngineFunction(AssignLoadingTokenFn));
        out.releaseLoadingToken =
            reinterpret_cast<decltype(out.releaseLoadingToken)>(ResolveEngineFunction(ReleaseLoadingTokenFn));
        out.ready = out.bakeStreamingContexts && out.createLoadingToken && out.assignLoadingToken &&
                    out.releaseLoadingToken;
        return out;
    }();
    return functions;
}

/// Rebuilds an entry's AnimSetCollectionLoadingToken from its animations, as WorkspotResource::OnPostLoad does.
void RebuildLoadingToken(void* aEntry)
{
    const auto& engine = GetEngineFunctions();
    alignas(8) uint8_t token[0x10] = {};
    engine.createLoadingToken(token, s_ws.animations->GetValuePtr<void>(aEntry), false, false);
    engine.assignLoadingToken(reinterpret_cast<uint8_t*>(aEntry) + LoadingTokenOffset, token);
    engine.releaseLoadingToken(token);
}

/// Depot path, or its hash written as decimal digits.
RED4ext::ResourcePath ParsePath(const RED4ext::CString& aText)
{
    const char* text = aText.c_str();
    if (!text || !*text)
    {
        return {};
    }

    uint64_t hash = 0;
    for (const char* c = text; *c; ++c)
    {
        if (*c < '0' || *c > '9')
        {
            return RED4ext::ResourcePath(text);
        }
        hash = hash * 10 + static_cast<uint64_t>(*c - '0');
    }

    return RED4ext::ResourcePath(hash);
}

/// Writes one animset entry: `rig`, a single cinematic animset, its loading handle and a cache hash.
bool WriteAnimsetEntry(void* aEntry, RED4ext::ResourcePath aRig, RED4ext::ResourcePath aAnimset, uint64_t aHash)
{
    RED4ext::RaRef<RED4ext::CResource> rig(aRig);
    s_ws.rig->type->Assign(s_ws.rig->GetValuePtr<void>(aEntry), &rig);

    void* setup = s_ws.animations->GetValuePtr<void>(aEntry);

    auto* gameplayType = ArrayType(s_ws.gameplay);
    gameplayType->Resize(s_ws.gameplay->GetValuePtr<void>(setup), 0);

    auto* cinematicsType = ArrayType(s_ws.cinematics);
    void* cinematics = s_ws.cinematics->GetValuePtr<void>(setup);
    if (!ResetArray(cinematicsType, cinematics, 1))
    {
        return false;
    }

    void* setupEntry = cinematicsType->GetElement(cinematics, 0);
    RED4ext::RaRef<RED4ext::CResource> animSet(aAnimset);
    s_ws.animSet->type->Assign(s_ws.animSet->GetValuePtr<void>(setupEntry), &animSet);
    s_ws.priority->SetValue<uint8_t>(setupEntry, 200);
    s_ws.hash->SetValue<uint64_t>(setup, aHash);

    auto* handlesType = ArrayType(s_ws.loadingHandles);
    void* handles = s_ws.loadingHandles->GetValuePtr<void>(aEntry);
    if (!ResetArray(handlesType, handles, 1))
    {
        return false;
    }

    RED4ext::Ref<RED4ext::CResource> loaded(aAnimset);
    handlesType->GetInnerType()->Assign(handlesType->GetElement(handles, 0), &loaded);
    return true;
}

/// WBSetWorkspotAnimation(workspot, rig, animset, animName, loop) -> Bool
///
/// Retargets a preview workspot (root sequence > sequence > clip) to `animName` from `animset` on `rig`.
/// `rig` and `animset` are depot paths or decimal path hashes.
/// No actor may be inside the workspot while it is rewritten.
void SetWorkspotAnimation(RED4ext::IScriptable* aContext, RED4ext::CStackFrame* aFrame, bool* aOut,
                          const RED4ext::rtti::IType* a4)
{
    RED4EXT_UNUSED_PARAMETER(aContext);
    RED4EXT_UNUSED_PARAMETER(a4);

    RED4ext::Handle<RED4ext::ISerializable> workspot;
    RED4ext::CString rigPath;
    RED4ext::CString animsetPath;
    RED4ext::CName animName;
    bool loop = true;

    RED4ext::GetParameter(aFrame, &workspot);
    RED4ext::GetParameter(aFrame, &rigPath);
    RED4ext::GetParameter(aFrame, &animsetPath);
    RED4ext::GetParameter(aFrame, &animName);
    RED4ext::GetParameter(aFrame, &loop);
    aFrame->code++; // ParamEnd

    if (aOut)
    {
        *aOut = false;
    }

    if (!s_ws.ready || !GetEngineFunctions().ready || !workspot.instance ||
        !workspot.instance->GetNativeType()->IsA(s_ws.resource))
    {
        return;
    }

    const RED4ext::ResourcePath rig = ParsePath(rigPath);
    const RED4ext::ResourcePath animset = ParsePath(animsetPath);
    if (rig.IsEmpty() || animset.IsEmpty() || animName.IsNone())
    {
        return;
    }

    auto* tree = s_ws.tree->GetValuePtr<RED4ext::Handle<RED4ext::ISerializable>>(workspot.instance)->instance;
    if (!tree || !tree->GetNativeType()->IsA(s_ws.treeCls))
    {
        return;
    }

    RED4ext::ISerializable* clip = nullptr;
    RED4ext::ISerializable* parent = nullptr;
    auto* root = s_ws.rootEntry->GetValuePtr<RED4ext::Handle<RED4ext::ISerializable>>(tree)->instance;
    if (!FindClip(root, clip, parent))
    {
        return;
    }

    auto* finalType = ArrayType(s_ws.finalAnimsets);
    void* finalAnimsets = s_ws.finalAnimsets->GetValuePtr<void>(tree);
    if (!ResetArray(finalType, finalAnimsets, 1))
    {
        return;
    }

    // animAnimSetup.hash keys the engine's animset collection cache: one value per rig + animset.
    uint64_t hash = RED4ext::FNV1a64("WorldBuilder.posePreview");
    hash = RED4ext::FNV1a64(reinterpret_cast<const uint8_t*>(&rig.hash), sizeof(rig.hash), hash);
    hash = RED4ext::FNV1a64(reinterpret_cast<const uint8_t*>(&animset.hash), sizeof(animset.hash), hash);

    if (!WriteAnimsetEntry(finalType->GetElement(finalAnimsets, 0), rig, animset, hash))
    {
        return;
    }

    s_ws.animName->SetValue<RED4ext::CName>(clip, animName);
    s_ws.idleAnim->SetValue<RED4ext::CName>(parent, animName);
    if (parent->GetNativeType()->IsA(s_ws.sequence))
    {
        s_ws.loop->SetValue<bool>(parent, loop);
        if (s_ws.previousLoop)
        {
            s_ws.previousLoop->SetValue<bool>(parent, loop);
        }
    }

    RebuildLoadingToken(finalType->GetElement(finalAnimsets, 0));
    GetEngineFunctions().bakeStreamingContexts(tree);

    if (aOut)
    {
        *aOut = true;
    }
}

/// WBWorkspotToolsReady() -> Bool
void WorkspotToolsReady(RED4ext::IScriptable* aContext, RED4ext::CStackFrame* aFrame, bool* aOut,
                        const RED4ext::rtti::IType* a4)
{
    RED4EXT_UNUSED_PARAMETER(aContext);
    RED4EXT_UNUSED_PARAMETER(a4);

    aFrame->code++; // ParamEnd

    if (aOut)
    {
        *aOut = s_ws.ready && GetEngineFunctions().ready;
    }
}

/// WBSplineToolsReady() -> Bool. Lets Lua detect the plugin and fall back to automatic tangents.
void SplineToolsReady(RED4ext::IScriptable* aContext, RED4ext::CStackFrame* aFrame, bool* aOut,
                      const RED4ext::rtti::IType* a4)
{
    RED4EXT_UNUSED_PARAMETER(aContext);
    RED4EXT_UNUSED_PARAMETER(a4);

    aFrame->code++; // ParamEnd

    if (aOut)
    {
        *aOut = s_ready;
    }
}
} // namespace

RED4EXT_C_EXPORT void RED4EXT_CALL PostRegisterTypes()
{
    ResolveTypes();
    ResolveWorkspotTypes();

    auto* rtti = RED4ext::CRTTISystem::Get();
    if (!rtti)
    {
        return;
    }

    {
        auto* func = RED4ext::CGlobalFunction::Create("WBSetSplinePoints", "WBSetSplinePoints", &SetSplinePoints);
        func->SetReturnType("Bool");
        func->AddParam("handle:Spline", "spline");
        func->AddParam("array:Vector3", "positions");
        func->AddParam("array:Vector3", "tangentsIn");
        func->AddParam("array:Vector3", "tangentsOut");
        func->AddParam("array:Bool", "automatic");
        rtti->RegisterFunction(func);
    }

    {
        auto* func = RED4ext::CGlobalFunction::Create("WBSplineToolsReady", "WBSplineToolsReady", &SplineToolsReady);
        func->SetReturnType("Bool");
        rtti->RegisterFunction(func);
    }

    {
        auto* func =
            RED4ext::CGlobalFunction::Create("WBSetWorkspotAnimation", "WBSetWorkspotAnimation", &SetWorkspotAnimation);
        func->SetReturnType("Bool");
        func->AddParam("handle:workWorkspotResource", "workspot");
        func->AddParam("String", "rig");
        func->AddParam("String", "animset");
        func->AddParam("CName", "animName");
        func->AddParam("Bool", "loop");
        rtti->RegisterFunction(func);
    }

    {
        auto* func =
            RED4ext::CGlobalFunction::Create("WBWorkspotToolsReady", "WBWorkspotToolsReady", &WorkspotToolsReady);
        func->SetReturnType("Bool");
        rtti->RegisterFunction(func);
    }
}

RED4EXT_C_EXPORT bool RED4EXT_CALL Main(RED4ext::v1::PluginHandle aHandle, RED4ext::v1::EMainReason aReason,
                                        const RED4ext::v1::Sdk* aSdk)
{
    RED4EXT_UNUSED_PARAMETER(aHandle);
    RED4EXT_UNUSED_PARAMETER(aSdk);

    if (aReason == RED4ext::v1::EMainReason::Load)
    {
        auto* rtti = RED4ext::CRTTISystem::Get();
        if (rtti)
        {
            rtti->AddPostRegisterCallback(PostRegisterTypes);
        }
    }

    return true;
}

RED4EXT_C_EXPORT void RED4EXT_CALL Query(RED4ext::v1::PluginInfo* aInfo)
{
    aInfo->name = PluginName;
    aInfo->author = PluginAuthor;
    aInfo->version = RED4EXT_V1_SEMVER(1, 2, 1);
    // Pinned: CGlobalFunction and CStackFrame layouts are compiled in and changed in 2.5, and the
    // workspot RVAs above belong to one exe, so a build for another patch must be refused rather
    // than corrupt the heap. Named explicitly so an SDK without 2.51 support fails to compile.
    aInfo->runtime = RED4EXT_V1_RUNTIME_VERSION_2_51;
    aInfo->sdk = RED4EXT_V1_SDK_VERSION_CURRENT;
}

RED4EXT_C_EXPORT uint32_t RED4EXT_CALL Supports()
{
    return RED4EXT_API_VERSION_1;
}
