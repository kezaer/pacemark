#!/bin/bash
set -euo pipefail

plist=$1
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
placeholder=$version
if [[ $placeholder == 0.0.0 ]]; then
  tag=$(git describe --tags --first-parent --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' --exclude '*-*' 2>/dev/null || true)
  if [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    version=${tag#v}
    plutil -replace CFBundleShortVersionString -string "$version" "$plist"
  fi
fi
if revision=$(git rev-parse --short=7 HEAD 2>/dev/null); then
  changes=$(git status --porcelain --untracked-files=normal)
  if [[ -n "$changes" ]]; then
    revision+="-dirty"
  elif [[ $placeholder != 0.0.0 && -n $(git tag --points-at HEAD --list "v$version") ]]; then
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
