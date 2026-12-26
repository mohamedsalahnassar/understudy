#!/usr/bin/env python3
"""Rewrites config/models.lock.json (repository, revision and SHA-256 of every file of the default models) from the models
installed on this Mac. `understudy doctor --verify-models` compares an installation with it. Local and read-only otherwise.
  scripts/model-lock.py
"""
import hashlib, json, os, re, sys
from pathlib import Path

def sha256(path, chunk=1 << 22):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while b := f.read(chunk): h.update(b)
    return h.hexdigest()

def brand(repo): return json.loads((repo / "config/brand.json").read_text())

def cli_name(repo): return brand(repo)["cliName"]

def support_dir(repo):
    env = os.environ.get(re.sub(r"[^A-Z0-9]", "_", cli_name(repo).upper()) + "_SUPPORT_DIR")
    return Path(env) if env else Path.home() / "Library/Application Support" / brand(repo)["supportDirName"]

def hub_dir():
    hf = os.environ.get("HF_HUB_CACHE")
    if hf: return Path(hf)
    return Path(os.environ.get("HF_HOME", Path.home() / ".cache/huggingface")) / "hub"

# ---------------------------------------------------------------- models

# The default models, as setup-models.sh installs them. Licences are the declared ones from the model cards,
# already recorded in docs/guide/models.md ("Licences"); they were not checked against a licence file.
MODELS = [
    dict(id="tree-judge", lanes=["L1", "L3"], repository="mlx-community/Qwen3-VL-2B-Instruct-4bit", kind="hub",
         licence="Apache-2.0", evidence="model card tag `license: apache-2.0` (docs/guide/models.md, Licences)"),
    dict(id="vision", lanes=["L2"], repository="Tongyi-MAI/MAI-UI-2B", kind="converted", local="models/MAI-UI-2B-4bit",
         licence="Apache-2.0", evidence="model card tag `license: apache-2.0` of the source repository (docs/guide/models.md, Licences)",
         conversion="mlx_vlm.convert -q --q-bits 4 --q-group-size 64 (scripts/setup-models.sh)"),
]

def snapshot_of(repository):
    root = hub_dir() / ("models--" + repository.replace("/", "--"))
    ref = root / "refs/main"
    snaps = sorted(p for p in (root / "snapshots").glob("*") if p.is_dir()) if (root / "snapshots").is_dir() else []
    rev = ref.read_text().strip() if ref.exists() else (snaps[0].name if snaps else None)
    return root, rev, (root / "snapshots" / rev if rev else None)

def file_list(folder):
    out = []
    for p in sorted(folder.rglob("*")):
        if p.name == ".DS_Store" or p.is_dir() or p.name.startswith(".cache"): continue
        real = p.resolve()
        if not real.is_file(): continue
        rel = p.relative_to(folder).as_posix()
        if rel.startswith(".cache/"): continue
        digest = sha256(real)
        # Hugging Face names large (LFS) blobs by their SHA-256: a free cross-check of what the cache holds.
        # (Compare the name the snapshot links to, not the end of a symlink chain: the cache may dedupe blobs.)
        linked = Path(os.readlink(p)).name if p.is_symlink() else real.name
        if re.fullmatch(r"[0-9a-f]{64}", linked) and linked != digest:
            sys.exit(f"model-lock: {p} is named {linked} but hashes to {digest}; the cache is damaged")
        out.append({"path": rel, "bytes": real.stat().st_size, "sha256": digest})
    return out

def build_model_lock(repo):
    entries = []
    for m in MODELS:
        _, rev, snap = snapshot_of(m["repository"])
        if m["kind"] == "hub":
            if not snap or not snap.is_dir(): sys.exit(f"model-lock: {m['repository']} is not in {hub_dir()}")
            e = dict(id=m["id"], lanes=m["lanes"], repository=m["repository"], revision=rev, source="huggingface-cache",
                     location=f"hub:models--{m['repository'].replace('/', '--')}/snapshots/{rev}")
            folder = snap
        else:
            folder = support_dir(repo) / m["local"]
            if not folder.is_dir(): sys.exit(f"model-lock: {folder} does not exist")
            e = dict(id=m["id"], lanes=m["lanes"], repository=m["repository"], revision=rev, source="converted-locally",
                     location="support:" + m["local"], conversion=m["conversion"],
                     note="Converted on the machine from the source revision. The converted files are locked as built here; "
                          "another conversion may not be byte-identical, so a second Mac verifies against its own lock.")
        e["licence"] = {"spdx": m["licence"], "evidence": m["evidence"]}
        e["files"] = file_list(folder)
        entries.append(e)
    return {"schema": "models-lock/1",
            "comment": "Offline integrity lock of the default models. `doctor --verify-models` re-hashes the installed files against it. "
                       "It detects change; it does not prove the weights are the publisher's (nothing here is signed by the publisher).",
            "models": entries}

if __name__ == "__main__":
    repo = Path(__file__).resolve().parent.parent
    lock = build_model_lock(repo)
    (repo / "config/models.lock.json").write_text(json.dumps(lock, indent=2) + "\n")
    print(f"wrote config/models.lock.json: {sum(len(m['files']) for m in lock['models'])} files, {len(lock['models'])} models")
