#!/bin/sh
# Xcode Cloud runs this right after it clones the repository (ci_scripts/ci_post_clone.sh).
#
# The GitHub build hands the team ID to Fastlane as the TEAMID secret. Xcode Cloud doesn't use Fastlane: it gives
# every script the team ID as CI_TEAM_ID, so nothing has to be set by hand. The ID goes into ConfigOverride.xcconfig,
# which Config.xcconfig includes and git ignores; nothing with the team ID is committed.
set -eu

# Local guard: preserve explicit authorization and verified Apple identity.
[ "${CI_XCODE_CLOUD:-}" = "TRUE" ] || exit 1
case "${CI_START_CONDITION:-}" in manual|manual_rebuild) ;; *) echo "Manual builds only"; exit 1 ;; esac
[ "${CI_WORKFLOW:-}" = "Trio Dev - Backup" ] || exit 1
case "${CI_BRANCH:-}" in ''|xcode-cloud-dev|refs/heads/xcode-cloud-dev) ;; *) echo "Unexpected branch"; exit 1 ;; esac
case "${CI_TEAM_ID:-}" in JZ282977XP|f8e88c4a-be60-46ae-b4dd-646f4649f454) ;; *) echo "Unexpected team"; exit 1 ;; esac
case "${CI_BUILD_NUMBER:-}" in *[!0-9]*|'') echo "Invalid build number"; exit 1 ;; esac
expected_id=org.nightscout.JZ282977XP.trio
case "${CI_BUNDLE_ID:-}" in "$expected_id"|''|org.nightscout.trio|org.nightscout..trio|'org.nightscout.$(DEVELOPMENT_TEAM).trio'|'org.nightscout.${DEVELOPMENT_TEAM}.trio'|'org.nightscout.##TEAM_ID##.trio') ;; *) echo "Unexpected bundle identifier"; exit 1 ;; esac
cd "${CI_PRIMARY_REPOSITORY_PATH:?Missing repository path}"
test -d Trio.xcworkspace
test -f Config.xcconfig
test -f Trio.xcworkspace/xcshareddata/swiftpm/Package.resolved

if [ -z "$CI_TEAM_ID" ]; then
    echo "error: no team ID: Xcode Cloud gave no CI_TEAM_ID"
    exit 1
fi
printf 'DEVELOPER_TEAM = %s\nAPP_BUILD_NUMBER = %s\nBUNDLE_IDENTIFIER = %s\n' JZ282977XP "$CI_BUILD_NUMBER" "$expected_id" > ConfigOverride.xcconfig
echo "Xcode Cloud: ConfigOverride.xcconfig written with the team ID"

# Optional, as the GitHub build's repository variable of the same name: the workflow's environment variable
# DEV_BRANCH_WARNING_DISABLED = true silences the startup warning on builds from a branch other than main. For forks
# that always build from their own branch; if you are testing dev, leave it out and keep the warning.
if [ "${DEV_BRANCH_WARNING_DISABLED:-}" = "true" ]; then
    echo 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) DEV_BRANCH_WARNING_DISABLED' >> ConfigOverride.xcconfig
    echo "Xcode Cloud: development branch warning disabled for this build"
fi

# Xcode Cloud may check out the commit without its branch. The app reads its branch from git (capture-build-details.sh),
# so a detached checkout would show "detached": the dev warning on main, no match for update notes naming a branch, no
# branch in logs and reports. Put the branch back.
if [ -n "${CI_BRANCH:-}" ]; then
    git checkout -B "${CI_BRANCH#refs/heads/}"
    echo "Xcode Cloud: on branch $CI_BRANCH"
fi

# the modules Trio builds from (LoopKit, OmnipodKit, G7SensorKit, ...)
# Refresh cached repository URLs before checking out the exact upstream gitlinks.
git submodule sync --recursive
git submodule update --init --recursive
submodules="$(git submodule status --recursive)"
[ -n "$submodules" ] || { echo "No submodule status available"; exit 1; }
if printf '%s\n' "$submodules" | grep -Eq '^[-+U]'; then
    echo "Uninitialized, mismatched or conflicted pinned submodule"
    exit 1
fi
for project in LoopKit/LoopKit.xcodeproj G6SensorKit/G6SensorKit.xcodeproj G7SensorKit/G7SensorKit.xcodeproj; do
    test -d "$project" || { echo "Missing required submodule project: $project"; exit 1; }
done

# Customize Trio, as the GitHub build does: the patches saved in patches/ (after the submodules, since patches can
# touch those too). A patch that doesn't apply stops the build, so it can't quietly be left out.
if ls ./patches/* > /dev/null 2>&1; then
    git apply ./patches/* --allow-empty -v --whitespace=fix
fi
