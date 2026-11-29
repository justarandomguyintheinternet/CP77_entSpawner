"""Splits extract_poses.wscript's poses_index.json into data/static/poses/vanilla/<rig>.txt + rigs.txt.

Usage: python split_poses_index.py <poses_index.json>
Keeps the rigs used by Character records (data/static/record_rigs.json).
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "data", "static", "poses", "vanilla")


def main(index_path):
    index = json.load(open(index_path, encoding="utf-8-sig"))
    records = json.load(open(os.path.join(ROOT, "data", "static", "record_rigs.json"), encoding="utf-8-sig"))["records"]
    wanted = {rig.lower() for key, rigs in records.items() if key.startswith("Character.") for rig in rigs}

    by_rig = {}
    for animset in index["animsets"]:
        rig = animset["rig"].lower()
        if rig in wanted:
            by_rig.setdefault(rig, []).append(animset)

    os.makedirs(OUT, exist_ok=True)
    for name in os.listdir(OUT):
        if name.endswith(".txt"):
            os.remove(os.path.join(OUT, name))

    used = set()
    manifest = []
    for rig in sorted(by_rig):
        stem = os.path.splitext(rig.split("\\")[-1])[0]
        file_name = stem
        suffix = 2
        while file_name in used:
            file_name = f"{stem}_{suffix}"
            suffix += 1
        used.add(file_name)

        animsets = sorted(by_rig[rig], key=lambda a: a["path"].lower())
        lines = ["#WorldBuilderPoses\t1", f"#rig\t{rig}"]
        clips = 0
        for animset in animsets:
            lines.append(f"S\t{animset['origin']}\t{animset['path']}")
            for name, ms, root_motion in sorted(animset["clips"], key=lambda c: c[0].lower()):
                lines.append(f"A\t{name}\t{ms}\t{root_motion}")
                clips += 1

        with open(os.path.join(OUT, file_name + ".txt"), "w", encoding="utf-8", newline="\r\n") as handle:
            handle.write("\n".join(lines) + "\n")
        manifest.append(f"{rig}\t{file_name}.txt\t{len(animsets)}\t{clips}")

    with open(os.path.join(OUT, "rigs.txt"), "w", encoding="utf-8", newline="\r\n") as handle:
        handle.write("\n".join(manifest) + "\n")

    print(f"{len(manifest)} rigs, {sum(len(v) for v in by_rig.values())} animsets")


if __name__ == "__main__":
    main(sys.argv[1])
