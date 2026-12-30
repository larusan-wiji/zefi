#!/bin/bash
# Checks the language files in Localization against the text in the code.
# English must have every string the screens use. Translations must keep the same %@ and %lld placeholders.
# Strings a translation is missing show in English and are listed here, so changing English text never blocks a change.
#   ./Tests/strings.sh           check every language
#   ./Tests/strings.sh --update  also add new strings to the English file and drop ones the code no longer uses
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build-cache
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
# The compiler lists every string passed to Text, Button, String(localized:) and the like.
swiftc -module-cache-path "$PWD/.build-cache" -target "$(uname -m)-apple-macos14.0" -swift-version 5 -parse-as-library Sources/*.swift -o "$WORK/zefi" -emit-localized-strings -emit-localized-strings-path "$WORK/keys"
python3 -I - "$WORK/keys" Localization "${1:-}" <<'PY'
import json, plistlib, re, subprocess, sys
from pathlib import Path
keys_dir, root, update = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3] == "--update"
keys = {}
for f in sorted(keys_dir.glob("*.stringsdata")):
    data = json.loads(f.read_text())
    for table, entries in data["tables"].items():
        if table != "Localizable": sys.exit(f"{data['source']} uses table {table}; keep everything in Localizable.")
        for e in entries: keys.setdefault(e["key"], f"{Path(data['source']).name}:{e['location']['startingLine']}")
keys.pop("", None)
SPEC = re.compile(r"%(?:(\d+)\$)?(#@(\w+)@|[-+ 0#']*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfeEgGcCsSpaAF])|%)")
def kind(letter): return "@" if letter in "@" else "f" if letter in "feEgGaAF" else "d"
def specs(text, variables=None):
    """Placeholders by position: {1: 'd', 2: '@'}. Variables of a plural rule take their type from the rule."""
    found, n = {}, 0
    for m in SPEC.finditer(text):
        if m.group(0) == "%%": continue
        n += 1; pos = int(m.group(1)) if m.group(1) else n
        if m.group(3):
            if variables is None or m.group(3) not in variables: raise ValueError(f"unknown plural rule {m.group(3)}")
            found[pos] = variables[m.group(3)]
        else: found[pos] = kind(m.group(4))
    return found
def read_strings(path):
    if not path.exists(): return {}
    out = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(path)], capture_output=True, text=True)
    if out.returncode: sys.exit(f"{path} is not a valid strings file: {out.stderr.strip()}")
    return json.loads(out.stdout)
def check_plural(key, entry):
    rules = {k: v for k, v in entry.items() if k != "NSStringLocalizedFormatKey"}
    types = {}
    for name, rule in rules.items():
        if rule.get("NSStringFormatSpecTypeKey") != "NSStringPluralRuleType" or "other" not in rule: raise ValueError(f"rule {name} needs NSStringPluralRuleType and an 'other' form")
        types[name] = kind(rule.get("NSStringFormatValueTypeKey", "d")[-1])
        for form, text in rule.items():
            if form.startswith("NSString"): continue
            if set(specs(text).values()) - {types[name]}: raise ValueError(f"rule {name}, form {form} has the wrong placeholder")
    return specs(entry["NSStringLocalizedFormatKey"], types)
def write_strings(path, values):
    def q(s): return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'
    lines = ["/* Zefi's text in English. The keys are the English text in the code: run ./Tests/strings.sh --update after changing it. */", ""]
    lines += [f"{q(k)} = {q(v)};" for k, v in sorted(values.items(), key=lambda kv: kv[0].lower())]
    path.write_text("\n".join(lines) + "\n")
problems, notes = [], []
languages = sorted(p for p in root.glob("*.lproj"))
if not any(p.name == "en.lproj" for p in languages): problems.append("Localization/en.lproj is missing; English is the default.")
for lang in languages:
    strings_path, plural_path = lang / "Localizable.strings", lang / "Localizable.stringsdict"
    strings = read_strings(strings_path)
    plurals = plistlib.loads(plural_path.read_bytes()) if plural_path.exists() else {}
    if lang.name == "en.lproj" and update:
        strings = {k: strings.get(k, k) for k in keys if k not in plurals}
        write_strings(strings_path, strings)
    english = lang.name == "en.lproj"
    for key, where in sorted(keys.items()):
        if key not in strings and key not in plurals: (problems if english else notes).append(f"{lang.name}: missing “{key}” ({where})")
    for key in sorted(set(strings) | set(plurals)):
        if key not in keys: (problems if english else notes).append(f"{lang.name}: “{key}” is no longer used by the code"); continue
        want = specs(key)
        try:
            got = check_plural(key, plurals[key]) if key in plurals else specs(strings[key])
        except (ValueError, KeyError) as error: problems.append(f"{lang.name}: “{key}”: {error}"); continue
        if got != want: problems.append(f"{lang.name}: “{key}” has placeholders {got}, the code has {want}")
    print(f"{lang.name[:-6]}: {len(set(strings) | set(plurals))} strings, {len(plurals)} with plural forms")
if notes: print("NOTE: these translations are out of date and show in English until someone updates them.\n" + "\n".join(notes))
if problems:
    print("\n".join(problems)); sys.exit(f"FAIL: {len(problems)} problems in the language files" + (". Run ./Tests/strings.sh --update to bring English up to date." if any(p.startswith("en.lproj") for p in problems) else ""))
print(f"PASS: English has all {len(keys)} strings, and every translation keeps its placeholders" + ("" if notes else ", with nothing missing"))
PY
