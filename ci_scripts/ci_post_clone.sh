#!/bin/sh
# Xcode Cloud only: prepare an ephemeral checkout. Keep dev and main untouched.
set -eu

[ "${CI_XCODE_CLOUD:-}" = "TRUE" ] || { echo "Xcode Cloud only"; exit 1; }
case "${CI_START_CONDITION:-}" in
  manual|manual_rebuild) ;;
  *) echo "Only manual Xcode Cloud runs are allowed."; exit 1 ;;
esac

: "${CI_PRIMARY_REPOSITORY_PATH:?Missing repository path}"
: "${CI_TEAM_ID:?Missing Apple team ID}"
: "${CI_BUILD_NUMBER:?Missing build number}"
case "$CI_BUILD_NUMBER" in
  *[!0-9]*|'') echo "Invalid build number"; exit 1 ;;
esac
expected_id="org.nightscout.${CI_TEAM_ID}.trio"
[ "${CI_BUNDLE_ID:-}" = "$expected_id" ] || { echo "Refusing to build an unexpected app identifier."; exit 1; }

cd "$CI_PRIMARY_REPOSITORY_PATH"
test -d Trio.xcworkspace
test -f Config.xcconfig
test -f Trio.xcworkspace/xcshareddata/swiftpm/Package.resolved

# Preserve upstream config: this file is ignored by Git.
printf 'DEVELOPER_TEAM = %s\nAPP_BUILD_NUMBER = %s\n' "$CI_TEAM_ID" "$CI_BUILD_NUMBER" > ConfigOverride.xcconfig

# Apple normally clones public submodules automatically. Fail clearly if absent.
for project in LoopKit/LoopKit.xcodeproj G6SensorKit/G6SensorKit.xcodeproj G7SensorKit/G7SensorKit.xcodeproj; do
  test -d "$project" || { echo "Missing required submodule project: $project"; exit 1; }
done

# Repair only the two missing project-level references observed in Dev 1.0.2.144.
# Leave package declarations, dependency versions, and source code unchanged.
python3 - <<'PY'
from pathlib import Path
import re

path = Path("Trio.xcodeproj/project.pbxproj")
text = path.read_text()
block = re.search(r"(?m)^([ \t]*packageReferences = \(\n)([\s\S]*?)(^[ \t]*\);)", text)
if not block:
    raise SystemExit("Project packageReferences block not found; review upstream project")
additions = []
for name in ("ASN1", "BigInt"):
    declaration = re.search(
        r"(?m)^\s*([0-9A-Fa-f]{24}) /\* XCRemoteSwiftPackageReference \"" + re.escape(name) + r"\" \*/ = \{",
        text,
    )
    product = re.search(r"(?m)^\s*productName = " + re.escape(name) + r";", text)
    if not product:
        continue
    if not declaration:
        raise SystemExit(f"Missing package declaration for {name}; review upstream project")
    ref = declaration.group(1)
    if not re.search(r"\b" + re.escape(ref) + r"\b", block.group(2)):
        additions.append(f'\t\t\t\t{ref} /* XCRemoteSwiftPackageReference "{name}" */,\n')
        print(f"Restoring existing project-level reference: {name}")
if additions:
    text = text[:block.end(2)] + "".join(additions) + text[block.end(2):]
    path.write_text(text)
print("Project preparation complete; Apple-managed signing remains enabled.")
PY

