#!/bin/bash
# Fails when a localized key in the code has no zh-Hans translation, or a translation has no key.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp -d)"
cd "$root"
if ! log=$(swift build --product Strait -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$out" 2>&1); then
    echo "$log" >&2
    exit 1
fi

python3 - "$out" Resources/zh-Hans.lproj/Localizable.strings <<'PY'
import glob, json, re, sys
keys = set()
for path in glob.glob(sys.argv[1] + "/*.stringsdata"):
    for table in json.load(open(path)).get("tables", {}).values():
        keys.update(entry["key"] for entry in table)
keys.discard("")
table = set(re.findall(r'^"((?:[^"\\]|\\.)*)"\s*=', open(sys.argv[2]).read(), re.M))
missing, unused = sorted(keys - table), sorted(table - keys)
for key in missing:
    print(f"missing translation: {key}")
for key in unused:
    print(f"unused translation: {key}")
print(f"{len(keys)} keys in code, {len(table)} translations")
sys.exit(1 if missing or unused else 0)
PY
