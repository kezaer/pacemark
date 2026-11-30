#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
catalog=Sources/PacemarkApp/Resources/Assets.xcassets/AppIcon.appiconset
art=Resources/Brand/pacemark-icon.svg
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
# Center the 100-unit source tile on the macOS 824/1024 grid.
sed 's/viewBox="0 0 100 100"/viewBox="-12.135922 -12.135922 124.271844 124.271844"/' "$art" > "$staging/mac.svg"
# At 16 px the 3-unit pace mark covers less than half a pixel. Give just that
# raster a 0.84 px stroke so the mark holds up against the green arc.
sed '/<line /s/stroke-width="3"/stroke-width="6.5"/' "$staging/mac.svg" > "$staging/mac-small.svg"
render() {
  local platform="$1" prefix="$2"
  shift 2
  if command -v rsvg-convert >/dev/null; then
    for size in "$@"; do
      rsvg-convert -w "$size" -h "$size" "$staging/$platform.svg" > "$catalog/${prefix}_$size.png"
    done
  else
    swift Scripts/render-icon.swift "$staging/$platform.svg" "$catalog/$prefix" "$@"
  fi
}
render mac-small icon 16
render mac icon 32 64 128 256 512 1024
app_art=Sources/PacemarkApp/Resources/AppIcon
mark=Resources/Brand/pacemark-mark.svg
# The menu bar tints this mark with source-atop, which preserves only the alpha.
# Cut a four-unit gutter around the pace mark before drawing the opaque tick.
awk '
  /^<svg / { root = $0 }
  /<path / {
    sub(/stroke="#5b6270"/, "stroke=\"#000\" stroke-opacity=\".28\"")
    sub(/stroke="#5fd17f"/, "stroke=\"#000\"")
    arcs = arcs "  " $0 "\n"
  }
  /<line / {
    sub(/stroke="#ffffff"/, "stroke=\"#000\"")
    tick = $0
    sub(/stroke-width="3"/, "stroke-width=\"11\"")
    knockout = $0
  }
  END {
    print root
    print "  <defs>"
    print "    <mask id=\"pace-gap\" maskUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"100\" height=\"100\">"
    print "      <rect width=\"100\" height=\"100\" fill=\"#fff\"/>"
    print "    " knockout
    print "    </mask>"
    print "  </defs>"
    print "  <g mask=\"url(#pace-gap)\">"
    printf "%s", arcs
    print "  </g>"
    print tick
    print "</svg>"
  }
' "$art" > "$mark"
cp "$art" "$app_art/pacemark-icon.svg"
cp "$mark" "$app_art/pacemark-mark.svg"
