// @author Akiway
// @version 1.0.0
//
// @description
// Indexes every body .anims of the game for the Spawned tab's NPC animation preview.
// Reads the unmodded copy of each file; files only mods ship are skipped.
// Writes raw/poses_index.json: { version, animsets: [{ path, origin, rig, clips: [[name, ms, rootMotion]] }] },
// origin "base" (content archives) or "ep1" (Phantom Liberty archives).
// Split into data/static/poses/vanilla/<rig>.txt with script/split_poses_index.py.

const BATCH_SIZE = 200;
const EXCLUDED = ["\\localization\\", "\\lipsync\\", "\\facial\\"];

function text(value) {
    if (value === null || value === undefined) return "";
    if (typeof value === "object" && "$value" in value) return String(value.$value);
    return String(value);
}

function depotPath(ref) {
    if (!ref || typeof ref !== "object") return "";
    return text(ref.DepotPath);
}

function clipsOf(root) {
    const clips = [];
    const seen = {};
    for (const entry of root.animations || []) {
        const anim = entry && entry.Data && entry.Data.animation && entry.Data.animation.Data;
        if (!anim) continue;

        const name = text(anim.name);
        const type = text(anim.animationType) || "Normal";
        if (name === "" || name === "None" || type !== "Normal" || seen[name]) continue;
        seen[name] = true;

        const motion = anim.motionExtraction;
        const rootMotion = motion !== null && motion !== undefined && !!(motion.Data || motion.HandleRefId);
        clips.push([name, Math.round((Number(anim.duration) || 0) * 1000), rootMotion ? 1 : 0]);
    }
    return clips;
}

/// "base", "ep1", or null when the winning copy comes from a mod (settled after reading the base copy).
function archiveOrigin(file) {
    let archive = "";
    try { archive = String(file.Archive.ArchiveAbsolutePath).toLowerCase(); } catch (e) {}
    if (archive.indexOf("\\archive\\pc\\content\\") >= 0) return "base";
    if (archive.indexOf("\\archive\\pc\\ep1\\") >= 0) return "ep1";
    return null;
}

const paths = [];
const origins = {};
for (const file of wkit.GetArchiveFiles()) {
    const path = text(file.FileName || file.Name);
    const lower = path.toLowerCase();
    if (!lower.endsWith(".anims")) continue;
    if (EXCLUDED.some((part) => lower.indexOf(part) >= 0)) continue;
    paths.push(path);
    origins[path] = archiveOrigin(file);
}
logger.Info("[poses] " + paths.length + " animsets to read");

const animsets = [];
let failed = 0;
let modOnly = 0;
for (let start = 0; start < paths.length; start += BATCH_SIZE) {
    const slice = paths.slice(start, start + BATCH_SIZE);
    const results = wkit.Batch("GameFileToJson", slice, 0, "base");
    for (let i = 0; i < slice.length; i++) {
        const path = slice[i];
        let root = null;
        try { root = JSON.parse(results[i]).Data.RootChunk; } catch (e) {}
        if (!root) {
            if (origins[path] === null) modOnly++; else failed++;
            continue;
        }

        let origin = origins[path];
        if (origin === null) {
            let inBase = null;
            try { inBase = wkit.BaseGameFile(path); } catch (e) {}
            origin = inBase ? "base" : "ep1";
        }

        const rig = depotPath(root.rig);
        const clips = clipsOf(root);
        if (rig === "" || rig === "0" || clips.length === 0) continue;
        animsets.push({ path: path, origin: origin, rig: rig, clips: clips });
    }
    logger.Info("[poses] " + Math.min(start + BATCH_SIZE, paths.length) + "/" + paths.length + ", kept " + animsets.length);
}

wkit.SaveToRaw("poses_index.json", JSON.stringify({ version: 1, animsets: animsets }));
logger.Info("[poses] done: " + animsets.length + " animsets, " + modOnly + " mod-only skipped, " + failed + " failed");
