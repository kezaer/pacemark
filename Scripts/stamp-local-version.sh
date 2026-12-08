#!/bin/bash
set -euo pipefail

plist=$1
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
if revision=$(git rev-parse --short=7 HEAD 2>/dev/null); then
  changes=$(git status --porcelain --untracked-files=normal)
  if [[ -n "$changes" ]]; then
    revision+="-dirty"
  elif [[ -n $(git tag --points-at HEAD --list "v$version") ]]; then
    exit 0
  fi
else
  revision=unknown
fi

plutil -insert PacemarkBuildDescription -string "$version-dev ($revision)" "$plist"
# Sparkle orders by CFBundleVersion. Published Pacemark builds start at 2,
# so a dev build can always be replaced by a published build.
plutil -replace CFBundleVersion -string 1 "$plist"
plutil -replace SUEnableAutomaticChecks -bool NO "$plist"
# Hide Sparkle's own automatic-install option in manual update dialogs.
plutil -replace SUAllowsAutomaticUpdates -bool NO "$plist"
