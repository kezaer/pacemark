#!/bin/sh
set -eu
scripts=$(cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/Scripts" "$fixture/Sources/PacemarkCore/Models" \
    "$fixture/Sources/PacemarkCore/Notifications" "$fixture/Sources/PacemarkCore/Providers" \
    "$fixture/Sources/PacemarkSharedUI"
cp "$scripts/check-pacemark-copy.sh" "$scripts/swift_copy.py" "$fixture/Scripts/"
git -C "$fixture" init --quiet

models="$fixture/Sources/PacemarkCore/Models"
alerts="$fixture/Sources/PacemarkCore/Notifications"
shared="$fixture/Sources/PacemarkSharedUI"
printf '%s\n' 'let modelCopy = "Can’t read usage."' > "$models/ModelCopy.swift"
printf '%s\n' 'let alertCopy = "Waiting…"' > "$alerts/AlertCopy.swift"
printf '%s\n' 'let transportPattern = #"waiting..."#' > "$fixture/Sources/PacemarkCore/Providers/Transport.swift"
printf '%s\n' "let command = \"Run 'codex login'.\"" > "$shared/SharedCopy.swift"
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

rm "$alerts/AlertCopy.swift"
for display_copy in "The users'" "Can\'t read the source."; do
    printf '%s\n' "let heading = \"$display_copy\"" > "$shared/SharedCopy.swift"
    if "$fixture/Scripts/check-pacemark-copy.sh" > "$fixture/errors" 2>&1; then
        echo 'Shared UI copy with a straight apostrophe unexpectedly passed.' >&2
        exit 1
    fi
    grep -F 'Sources/PacemarkSharedUI/SharedCopy.swift:1:' "$fixture/errors"
done

rm "$shared/SharedCopy.swift"
printf '%s\n' 'let center = UNUserNotificationCenter.current()' > "$alerts/AlertCopy.swift"
if "$fixture/Scripts/check-pacemark-copy.sh" > "$fixture/errors" 2>&1; then
    echo 'Notification Center banner route unexpectedly passed.' >&2
    exit 1
fi
grep -F 'use Pacemark callouts for alerts' "$fixture/errors"

rm "$alerts/AlertCopy.swift"
printf '%s\n' 'struct Head''roomMeter {}' > "$models/ProductName.swift"
git -C "$fixture" add "$models/ProductName.swift"
if "$fixture/Scripts/check-pacemark-copy.sh" > "$fixture/errors" 2>&1; then
    echo 'Legacy product identifier unexpectedly passed.' >&2
    exit 1
fi
grep -F 'unexpected legacy reference' "$fixture/errors"

rm "$models/ProductName.swift"
mkdir -p "$fixture/Sources/PacemarkApp/UI/Settings"
notice="$fixture/Sources/PacemarkApp/PacemarkImportNotice.swift"
about="$fixture/Sources/PacemarkApp/UI/Settings/AboutPane.swift"
printf '%s\n' 'let sourceID = "com.kylezan''tos.head''room"' 'Text("Imported your settings from your previous app.")' > "$notice"
printf '%s\n' 'Text("Based on Head''room by Kyle Zan''tos.")' > "$about"
git -C "$fixture" add "$notice" "$about"
"$fixture/Scripts/check-pacemark-copy.sh"

printf '%s\n' 'Button("Quit Head''room") {}' >> "$notice"
if "$fixture/Scripts/check-pacemark-copy.sh" > "$fixture/errors" 2>&1; then
    echo 'Legacy import button copy unexpectedly passed.' >&2
    exit 1
fi
grep -F 'PacemarkImportNotice.swift:3: unexpected legacy reference' "$fixture/errors"
rm "$notice"

printf '%s\n' 'Text("Open the mobile widget")' > "$fixture/Sources/PacemarkApp/UI/Unsupported.swift"
if "$fixture/Scripts/check-pacemark-copy.sh" > "$fixture/errors" 2>&1; then
    echo 'Unsupported product feature copy unexpectedly passed.' >&2
    exit 1
fi
grep -F 'omit widget and mobile references' "$fixture/errors"
