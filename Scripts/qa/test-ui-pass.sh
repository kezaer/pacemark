#!/bin/bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/Scripts/qa" "$fixture/bin"
cp "$scripts/qa/ui-pass.sh" "$fixture/Scripts/qa/"

cat > "$fixture/Scripts/check-test-preferences.sh" <<'SH'
#!/bin/bash
set -eu
[[ $1 == --allow-qa-profile ]] || exit 25
shift
"$@"
test ! -e "$PASS_OUTPUT/complete" || exit 24
exit "$GUARD_RESULT"
SH
cat > "$fixture/Scripts/qa/pacemark-qa" <<'SH'
#!/bin/bash
if [[ $1 == run ]]; then
    export PACEMARK_QA_RUN_DIR=test
    shift 2
    exec "$@"
fi
if [[ $1 == ax && $2 == tree ]]; then
    echo '47–53% left is on pace.'
    echo '43–57% left is on pace.'
fi
SH
printf '#!/bin/sh\nexit 0\n' > "$fixture/bin/python3"
cp "$fixture/bin/python3" "$fixture/bin/sleep"
chmod +x "$fixture/Scripts/check-test-preferences.sh" "$fixture/Scripts/qa/pacemark-qa" "$fixture/bin/"*
export PATH="$fixture/bin:$PATH"

for result in 1 0; do
    export GUARD_RESULT="$result" PASS_OUTPUT="$fixture/pass-$result"
    status=0
    "$fixture/Scripts/qa/ui-pass.sh" "$PASS_OUTPUT" --pace-states > "$fixture/log" 2>&1 || status=$?
    if [[ $status != "$result" ]]; then
        cat "$fixture/log" >&2
        echo "QA wrapper returned $status, expected $result" >&2
        exit 1
    fi
    if [[ $result != 0 ]]; then
        test ! -e "$PASS_OUTPUT/complete"
    else
        test -f "$PASS_OUTPUT/complete"
    fi
done
echo 'QA completion marker waits for the outer guard.'
