#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# XcodeGen stores paths relative to the output directory. Generate from a clean
# copy at the same root layout and leave the builder's editor/project alone.
git archive HEAD | tar -xf - -C "$scratch"
(cd "$scratch" && xcodegen generate --quiet)
diff -u Pacemark.xcodeproj/project.pbxproj "$scratch/Pacemark.xcodeproj/project.pbxproj" ||
    { echo 'Pacemark.xcodeproj differs from project.yml. Run xcodegen generate and commit the result.' >&2; exit 1; }
