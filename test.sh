#!/bin/sh
# Builds the app, checks that every text is translated and plays through all Git cases in a throwaway repository.
set -e
cd "$(dirname "$0")"
./build.sh
"build/Worktree Widget.app/Contents/MacOS/WorktreeWidget" --self-test

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ROOT=$PWD
cd "$TMP"
swiftc -target "$(uname -m)-apple-macos14" -c -parse-as-library -emit-localized-strings -emit-localized-strings-path "$TMP" \
    "$ROOT"/Sources/Agent.swift "$ROOT"/Sources/Core.swift "$ROOT"/Sources/Status.swift "$ROOT"/Sources/Model.swift \
    "$ROOT"/Sources/HelpView.swift "$ROOT"/Sources/MainView.swift "$ROOT"/Sources/Widget.swift
cd "$ROOT"
python3 - "$TMP" <<'PY'
import glob, json, plistlib, re, subprocess, sys
used = {e["key"] for f in glob.glob(sys.argv[1] + "/*.stringsdata") for t in json.load(open(f))["tables"].values() for e in t}
load = lambda f: plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", f]))
placeholders = lambda s: sorted(re.findall(r"%(?:\d\$)?(@|lld)", s))
bad = 0
plurals = set(load("Resources/en.lproj/Localizable.stringsdict"))
for lang in sorted(glob.glob("Resources/*.lproj")):
    if lang.endswith("en.lproj"): continue
    texts = load(lang + "/Localizable.strings")
    known = set(texts) | set(load(lang + "/Localizable.stringsdict"))
    wrong = [k for k, v in texts.items() if placeholders(k) != placeholders(v)]
    for what, keys in [("missing", used - known), ("unused", known - used), ("wrong placeholders", wrong)]:
        for key in keys: bad += 1; print("FAIL", lang, what + ":", key)
assert len(used) > 50, "no texts extracted"
print("FAIL" if bad else "ok  ", len(used), "texts in", len(glob.glob("Resources/*.lproj")), "languages")
sys.exit(bad > 0)
PY
