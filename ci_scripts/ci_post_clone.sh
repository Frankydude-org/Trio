#!/bin/sh
# Xcode Cloud only: prepare an ephemeral checkout of the stable branch.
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
# Xcode Cloud reported a team UUID on build 2, not the 10-character
# signing team ID. Map only the observed UUID or the verified signing ID.
signing_team="JZ282977XP"
echo "Cloud team: $CI_TEAM_ID"
echo "Cloud workflow: ${CI_WORKFLOW:-<unset>}"
echo "Cloud branch: ${CI_BRANCH:-<unset>}"
echo "Cloud product identifier: ${CI_BUNDLE_ID:-<unset>}"
case "$CI_TEAM_ID" in
  JZ282977XP|f8e88c4a-be60-46ae-b4dd-646f4649f454) ;;
  *) echo "Unexpected Apple team: $CI_TEAM_ID"; exit 1 ;;
esac
[ "${CI_WORKFLOW:-}" = "Trio Main - Stable" ] || { echo "Unexpected workflow: ${CI_WORKFLOW:-<unset>}"; exit 1; }
case "${CI_BRANCH:-}" in
  ''|xcode-cloud-main|refs/heads/xcode-cloud-main) ;;
  *) echo "Unexpected branch: $CI_BRANCH"; exit 1 ;;
esac
expected_id="org.nightscout.JZ282977XP.trio.main"
case "${CI_BUNDLE_ID:-}" in
  "$expected_id") ;;
  ''|org.nightscout.trio.main|org.nightscout..trio.main|'org.nightscout.$(DEVELOPMENT_TEAM).trio.main'|'org.nightscout.${DEVELOPMENT_TEAM}.trio.main'|'org.nightscout.##TEAM_ID##.trio.main')
    echo "Product identifier not yet resolved; setting the verified Stable identifier locally."
    ;;
  *) echo "Refusing unexpected product identifier: $CI_BUNDLE_ID (expected $expected_id)"; exit 1 ;;
esac

cd "$CI_PRIMARY_REPOSITORY_PATH"
test -d Trio.xcworkspace || { echo "Missing Trio.xcworkspace"; exit 1; }
test -f Config.xcconfig || { echo "Missing Config.xcconfig"; exit 1; }
test -f Trio.xcworkspace/xcshareddata/swiftpm/Package.resolved || { echo "Missing workspace Package.resolved"; exit 1; }

# Preserve upstream config: this file is ignored by Git.
printf 'DEVELOPER_TEAM = %s\nAPP_BUILD_NUMBER = %s\nBUNDLE_IDENTIFIER = %s\n' "$signing_team" "$CI_BUILD_NUMBER" "$expected_id" > ConfigOverride.xcconfig
echo "Prepared ConfigOverride.xcconfig for $expected_id (build $CI_BUILD_NUMBER)"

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

# App Store validation requires the embedded Watch app to share the iOS
# marketing version. Keep all three embedded delivery targets in sync
# with the upstream APP_VERSION and the Xcode Cloud build counter.
suffixes = (".watchkitapp", ".watchkitapp.TrioWatchComplication", ".LiveActivity")
counts = dict.fromkeys(suffixes, 0)
settings_pattern = re.compile(r"(?m)^\t\t\tbuildSettings = \{\n[\s\S]*?^\t\t\t\};")

def align_versions(match):
    settings = match.group(0)
    for suffix in suffixes:
        bundle = 'PRODUCT_BUNDLE_IDENTIFIER = "$(BUNDLE_IDENTIFIER)' + suffix + '";'
        if bundle not in settings:
            continue
        counts[suffix] += 1
        for key, value in (("MARKETING_VERSION", '"$(APP_VERSION)"'),
                           ("CURRENT_PROJECT_VERSION", '"$(APP_BUILD_NUMBER)"')):
            settings, count = re.subn(
                r"(?m)^(\s*" + key + r" = )[^;\n]+;",
                lambda m: m.group(1) + value + ";",
                settings,
            )
            if count != 1:
                raise SystemExit(f"Unexpected {key} configuration for {suffix}; review upstream project")
        return settings
    return settings

updated = settings_pattern.sub(align_versions, text)
if any(count != 2 for count in counts.values()):
    raise SystemExit(f"Unexpected embedded target configuration counts: {counts}")
for suffix, count in counts.items():
    print(f"Aligned marketing version and build number for {suffix} ({count} configurations)")
path.write_text(updated)
print("Project preparation complete; Apple-managed signing remains enabled.")
PY

