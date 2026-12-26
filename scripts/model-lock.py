#!/usr/bin/env python3
"""Packs the two default models for a release and locks them. Local only; publishes nothing.
  scripts/model-lock.py            dist/models/<name>.tar and config/models.lock.json, from the models installed on this Mac
`setup --models` downloads those files and checks them against the lock; `doctor --verify-models` compares every installed file.
"""
import hashlib, json, os, shutil, subprocess, sys, tarfile
from pathlib import Path

RELEASE = "https://github.com/mohamedsalahnassar/understudy/releases/download/models-1"
REPO = Path(__file__).resolve().parent.parent
HUB = Path(os.environ.get("HF_HOME", Path.home() / ".cache/huggingface")) / "hub"
SUPPORT = Path.home() / "Library/Application Support" / json.loads((REPO / "config/brand.json").read_text())["supportDirName"]

# Licences are the declared ones of the model cards; config/model-notices has the text and says what was changed by whom.
MODELS = [
    dict(name="Qwen3-VL-2B-Instruct-4bit", id="tree-judge", lanes=["L1", "L3"], repository="mlx-community/Qwen3-VL-2B-Instruct-4bit",
         revision="9c4f5209e57b31f4b9dfba735de3fb983739c9cc", base="Qwen/Qwen3-VL-2B-Instruct"),
    dict(name="MAI-UI-2B-4bit", id="vision", lanes=["L2"], repository="Tongyi-MAI/MAI-UI-2B",
         revision="503050934809558c8dfd2ddedaf9621fa74ac2de", base="Tongyi-MAI/MAI-UI-2B",
         conversion="mlx_vlm convert -q --q-bits 4 --q-group-size 64"),
]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while b := f.read(1 << 22): h.update(b)
    return h.hexdigest()


def source(m):
    here = SUPPORT / "models" / m["name"]
    if here.is_dir(): return here
    hub = HUB / ("models--" + m["repository"].replace("/", "--")) / "snapshots" / m["revision"]
    if hub.is_dir() and "conversion" not in m: return hub
    sys.exit(f"model-lock: {m['name']} is not installed")


def pack(m, out):
    """The same bytes every time: sorted names, no owner, no date."""
    folder = out / m["name"]
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    for f in sorted(source(m).iterdir()):
        if f.name not in (".gitattributes", ".DS_Store", "LICENSE", "NOTICE.md") and f.resolve().is_file():
            subprocess.run(["cp", "-c", str(f.resolve()), str(folder / f.name)], check=True)       # a clone: takes no space
    shutil.copy(REPO / "config/model-notices/LICENSE-2.0.txt", folder / "LICENSE")
    shutil.copy(REPO / f"config/model-notices/{m['name']}.md", folder / "NOTICE.md")
    files, tar = sorted(folder.iterdir()), out / f"{m['name']}.tar"
    with tarfile.open(tar, "w", format=tarfile.USTAR_FORMAT) as t:
        for f in files:
            i = tarfile.TarInfo(f"{m['name']}/{f.name}")
            i.size, i.mode = f.stat().st_size, 0o644
            with open(f, "rb") as data: t.addfile(i, data)
    entry = {**m, "source": "release", "location": f"support:models/{m['name']}", "licence": {"spdx": "Apache-2.0", "evidence": "model card tag `license: apache-2.0`"},
             "archive": {"file": tar.name, "bytes": tar.stat().st_size, "sha256": sha256(tar)},
             "files": [{"path": f.name, "bytes": f.stat().st_size, "sha256": sha256(f)} for f in files]}
    shutil.rmtree(folder)
    if entry["archive"]["bytes"] >= 2 << 30: sys.exit(f"model-lock: {tar.name} is too big for a GitHub release (2 GiB)")
    return entry


if __name__ == "__main__":
    out = REPO / "dist/models"
    lock = {"schema": "models-lock/1", "release": RELEASE,
            "comment": "The default models as they are in the release above. `setup --models` checks the downloads against it, `doctor --verify-models` the installed files. "
                       "It detects change; it does not prove the weights are the publisher's (they don't sign them).",
            "models": [pack(m, out) for m in MODELS]}
    (REPO / "config/models.lock.json").write_text(json.dumps(lock, indent=2) + "\n")
    for m in lock["models"]: print(f"{out / m['archive']['file']}  {m['archive']['bytes'] / 1e6:.0f} MB")
