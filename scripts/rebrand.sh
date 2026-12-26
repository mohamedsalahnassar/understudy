#!/bin/zsh
# Regenerates everything derived from config/brand.json. Safe to run any number of times.
#
#   scripts/rebrand.sh                 write Brand.generated.swift and the design files
#   scripts/rebrand.sh --check         write nothing; exit 1 if something is stale
#   scripts/rebrand.sh --audit [NAME]  list tracked lines that still mention NAME (default: current name),
#                                      except code identifiers such as <Name>Core
#
# What a rename changes, and what it does not: docs/development/rebranding.md
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-}"
case "$mode" in
  ""|--check|--audit) ;;
  -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
  *) print -u2 "rebrand: unknown option '$mode' (try --help)"; exit 64 ;;
esac

if [[ "$mode" == "--audit" ]]; then
  name="${2:-$(plutil -extract productName raw -o - config/brand.json)}"
  print "Tracked files mentioning '$name':"
  # Followed by a letter means a code identifier (module or type name), which a rename may keep.
  pattern="$(print -r -- "$name" | sed 's/[][\\.*^$(){}?+|/]/\\&/g')([^A-Za-z]|\$)"
  git grep -n -i -I -E -e "$pattern" -- . || print "  none"
  exit 0
fi

python3 - "$mode" <<'PY'
import json, re, sys

check = sys.argv[1] == "--check"
with open("config/brand.json", encoding="utf-8") as f:
    brand = json.load(f)

# key -> (pattern, what a valid value looks like)
rules = {
    "productName": (r"[^\x00-\x1f/\\:\"]{1,40}", "1-40 characters, no / \\ : or quotes"),
    "tagline": (r"[^\x00-\x1f]{0,120}", "one line, up to 120 characters"),
    "cliName": (r"[a-z][a-z0-9-]{1,30}", "lowercase letters, digits and hyphens"),
    "bundleIdentifier": (r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", "reverse DNS, such as com.example.app"),
    "workDirName": (r"\.?[A-Za-z0-9_-]{1,40}", "a single directory name"),
    "playbookExtension": (r"(\.[a-z0-9]+)+", "such as .feature.md"),
    "supportDirName": (r"[^\x00-\x1f/\\:\"]{1,40}", "a single directory name"),
}
problems = [f"  {key}: {hint}" for key, (pattern, hint) in rules.items()
            if not isinstance(brand.get(key), str) or not re.fullmatch(pattern, brand[key])
            or brand[key] in (".", "..")]
if problems:
    sys.exit("rebrand: config/brand.json is invalid\n" + "\n".join(problems))


def swift(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


fields = ["productName", "tagline", "cliName", "bundleIdentifier",
          "workDirName", "playbookExtension", "supportDirName"]
lines = ["// GENERATED from config/brand.json by scripts/rebrand.sh — do not edit by hand.",
         "public enum Brand {"]
lines += [f"  public static let {k} = {swift(brand[k])}" for k in fields]
lines += [f"  public static let version = {swift(brand.get('version', '0.1.0-dev'))}", "}"]
content = "\n".join(lines) + "\n"

path = "Sources/UnderstudyCore/Brand.generated.swift"
try:
    with open(path, encoding="utf-8") as f:
        current = f.read()
except FileNotFoundError:
    current = None
if current == content:
    print(f"rebrand: {path} up to date")
elif check:
    sys.exit(f"rebrand: {path} is stale")
else:
    with open(path, "w", encoding="utf-8") as f:
        f.write(content)
    print(f"rebrand: wrote {path}")
PY

if [[ "$mode" == "--check" ]]; then
  python3 scripts/gen-design.py --check
else
  python3 scripts/gen-design.py
fi
