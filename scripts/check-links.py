#!/usr/bin/env python3
"""Links between the Markdown files of the repository, and the pictures in them: does the file and the heading exist? Exits 1 if not."""
import re, subprocess, sys, pathlib
root = pathlib.Path(__file__).resolve().parent.parent
def slug(h):
    h = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", h).strip().lower().replace("`", "")
    return re.sub(r"[^\w\- ]", "", h).replace(" ", "-")
def text(p): return re.sub(r"```.*?```", "", p.read_text(), flags=re.S)
bad = 0
names = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "*.md"], cwd=root, capture_output=True, text=True, check=True).stdout.split("\n")
for f in [root / n for n in sorted(names) if n and (root / n).exists()]:
    for m in re.finditer(r"""\]\((?!https?:|mailto:)([^)\s]+)\)|(?:src|srcset|href)="(?!https?:|mailto:)([^"]+)\"""", text(f)):
        path, _, anchor = (m[1] or m[2]).partition("#")
        t = (f.parent / path).resolve() if path else f
        if not t.exists(): print(f"{f.relative_to(root)}: no file {path}"); bad += 1
        elif anchor and t.suffix == ".md" and anchor not in {slug(x) for x in re.findall(r"^#+ (.*)$", text(t), re.M)}:
            print(f"{f.relative_to(root)}: no heading #{anchor} in {path or f.name}"); bad += 1
sys.exit(1 if bad else 0)
