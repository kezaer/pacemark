#!/bin/sh
set -eu
scripts=$(cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/Scripts" "$fixture/Sources/PacemarkCore/Models" \
    "$fixture/Sources/PacemarkCore/Notifications" "$fixture/Sources/PacemarkCore/Providers"
cp "$scripts/check-pacemark-copy.sh" "$scripts/swift_copy.py" "$fixture/Scripts/"
git -C "$fixture" init --quiet

models="$fixture/Sources/PacemarkCore/Models"
alerts="$fixture/Sources/PacemarkCore/Notifications"
printf '%s\n' 'let modelCopy = "Can’t read usage."' > "$models/ModelCopy.swift"
printf '%s\n' 'let alertCopy = "Waiting…"' > "$alerts/AlertCopy.swift"
printf '%s\n' 'let transportPattern = #"waiting..."#' > "$fixture/Sources/PacemarkCore/Providers/Transport.swift"
"$fixture/Scripts/check-pacemark-copy.sh"

printf '%s\n' "let modelCopy = \"Can't read usage.\"" > "$models/ModelCopy.swift"
if "$fixture/Scripts/check-pacemark-copy.sh" > "$fixture/errors" 2>&1; then
    echo 'Model copy with a straight apostrophe unexpectedly passed.' >&2
    exit 1
fi
grep -F 'Sources/PacemarkCore/Models/ModelCopy.swift:1:' "$fixture/errors"

rm "$models/ModelCopy.swift"
printf '%s\n' 'let alertCopy = #"Waiting..."#' > "$alerts/AlertCopy.swift"
if "$fixture/Scripts/check-pacemark-copy.sh" > "$fixture/errors" 2>&1; then
    echo 'Notification copy with a straight ellipsis unexpectedly passed.' >&2
    exit 1
fi
grep -F 'Sources/PacemarkCore/Notifications/AlertCopy.swift:1:' "$fixture/errors"
