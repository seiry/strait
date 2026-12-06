#!/bin/bash
# Fails when a localized key in the code is missing from a language's table, or a table has a stale key.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp -d)"
cd "$root"
if ! log=$(swift build --product Strait -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$out" 2>&1); then
    echo "$log" >&2
    exit 1
fi

python3 - "$out" Resources/*.lproj/Localizable.strings <<'PY'
import glob, json, re, sys
keys = set()
for path in glob.glob(sys.argv[1] + "/*.stringsdata"):
    for table in json.load(open(path)).get("tables", {}).values():
        keys.update(entry["key"] for entry in table)
keys.discard("")
failed = False
for path in sys.argv[2:]:
    table = set(re.findall(r'^"((?:[^"\\]|\\.)*)"\s*=', open(path).read(), re.M))
    for key in sorted(keys - table):
        print(f"{path}: missing: {key}")
    for key in sorted(table - keys):
        print(f"{path}: unused: {key}")
    failed |= bool(keys ^ table)
    print(f"{path}: {len(table)} of {len(keys)} keys")
sys.exit(1 if failed else 0)
PY
