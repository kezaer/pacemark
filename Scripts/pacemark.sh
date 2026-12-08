#!/bin/bash
set -euo pipefail
quit_pacemark() {
    osascript -l JavaScript - "$@" <<'JXA'
ObjC.import('AppKit')
ObjC.bindFunction('getpgid', ['int', ['int']])

function isRunning(app) {
    // NSRunningApplication's termination flag can lag while osascript waits.
    const pid = app.processIdentifier
    return pid > 0 && $.getpgid(pid) !== -1
}

function isNonFixture(app) {
    // Older QA copies can share the production bundle identifier.
    const task = $.NSTask.alloc.init
    const output = $.NSPipe.pipe
    task.launchPath = '/bin/ps'
    task.arguments = ['-ww', '-p', String(app.processIdentifier), '-o', 'command=']
    task.standardOutput = output
    task.launch
    const data = output.fileHandleForReading.readDataToEndOfFile
    task.waitUntilExit
    const command = ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding))
    if (task.terminationStatus !== 0 || !command) {
        if (!isRunning(app)) return false
        throw Error('Could not identify the running Pacemark instance. Try again after it closes.')
    }
    return !/(^|\s)--qa-display(\s|$)/.test(command)
}

function run(args) {
    const target = args[0] && ObjC.unwrap($.NSURL.fileURLWithPath(args[0]).URLByResolvingSymlinksInPath.path)
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('com.kezaer.pacemark')
    const matching = []
    for (let i = 0; i < apps.count; i++) {
        const app = apps.objectAtIndex(i)
        if (!isRunning(app) || app.bundleURL.isNil()) continue
        const path = ObjC.unwrap(app.bundleURL.URLByResolvingSymlinksInPath.path)
        if (ObjC.unwrap(app.bundleURL.lastPathComponent) === 'QA Fixture.app'
            || (target && path !== target) || !isNonFixture(app)) continue
        matching.push(app)
    }
    for (const app of matching) app.terminate
    const deadline = Date.now() + 30000
    while (matching.some(isRunning)) {
        if (Date.now() >= deadline) {
            throw Error(target ? `Pacemark at ${target} did not quit within 30 seconds. Installation canceled.`
                : 'Pacemark did not quit within 30 seconds.')
        }
        delay(0.1)
    }
    if (target) return matching.length > 0
}
JXA
}

sparkle_helper_pids() {
    local bundle_id=$1 cache=$2 pids= status=0 pid command
    pids=$(/usr/bin/pgrep -x 'Autoupdate|Updater') || status=$?
    if [[ "$status" == 1 ]]; then return 0; fi
    if [[ "$status" != 0 ]]; then return "$status"; fi
    for pid in $pids; do
        command=$(/bin/ps -ww -p "$pid" -o command=) || continue
        case "$command" in
            /*/Sparkle.framework/Autoupdate" $bundle_id "*|\
            /*/Sparkle.framework/Versions/*/Autoupdate" $bundle_id "*|\
            "$cache"/Launcher/*/Updater.app/Contents/MacOS/Updater" "*)
                printf '%s\n' "$pid" ;;
        esac
    done
}

cancel_sparkle_update() {
    local bundle_id=$1 cache=$2 domain job service pids pid signaled=' '
    local deadline=$((SECONDS + 10))
    if [[ -L "$cache" || -L "${cache%/*}" ]]; then
        echo "Pacemark installation canceled. The Sparkle cache path is a symbolic link." >&2
        return 1
    fi

    # Sparkle submits launch-once jobs. Unload them before signaling any helper
    # still exiting or already detached from its job.
    for domain in system "gui/$UID" "user/$UID"; do
        for job in updater progress; do
            service="$domain/$bundle_id-sparkle-$job"
            if launchctl print "$service" >/dev/null 2>&1; then
                if ! launchctl bootout "$service" && launchctl print "$service" >/dev/null 2>&1; then
                    echo "Pacemark installation canceled. Could not stop Sparkle job $service." >&2
                    return 1
                fi
            fi
        done
    done
    while :; do
        pids=$(sparkle_helper_pids "$bundle_id" "$cache") || {
            echo "Pacemark installation canceled. Could not inspect Sparkle helpers." >&2
            return 1
        }
        [[ -n "$pids" ]] || break
        if (( SECONDS >= deadline )); then
            echo "Pacemark installation canceled. A Sparkle helper is still running." >&2
            return 1
        fi
        for pid in $pids; do
            if [[ "$signaled" != *" $pid "* ]]; then
                kill -TERM "$pid" || true
                signaled+="$pid "
            fi
        done
        sleep 0.1
    done
    if ! rm -rf -- "$cache/Installation" "$cache/PersistentDownloads" "$cache/Launcher"; then
        echo "Pacemark installation canceled. Could not remove Sparkle's staged update." >&2
        return 1
    fi
}

bundle_version() {
    local plist="$1/Contents/Info.plist" short build description
    short=$(plutil -extract CFBundleShortVersionString raw "$plist") || return 1
    build=$(plutil -extract CFBundleVersion raw "$plist") || return 1
    description=$(plutil -extract PacemarkBuildDescription raw "$plist" 2>/dev/null) || description=
    printf '%s (%s)%s\n' "$short" "$build" "${description:+ [$description]}"
}

verify_install_bundle() {
    local app=$1 executable
    if ! executable=$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist" 2>/dev/null) ||
        [[ -z "$executable" || "$executable" == */* ||
           ! -f "$app/Contents/MacOS/$executable" || ! -x "$app/Contents/MacOS/$executable" ]]; then
        echo "Pacemark installation canceled. The build has no executable." >&2
        return 1
    fi
    if ! codesign --verify --deep --strict "$app"; then
        echo "Pacemark installation canceled. The build's code signature failed verification." >&2
        return 1
    fi
}

exchange_bundles() {
    /usr/bin/python3 - "$1" "$2" <<'PYTHON'
import ctypes
import os
import sys

rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
rename.restype = ctypes.c_int
RENAME_SWAP = 0x00000002  # macOS sys/stdio.h

if rename(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), RENAME_SWAP):
    raise SystemExit(f"Could not exchange Pacemark bundles: {os.strerror(ctypes.get_errno())}")
PYTHON
}

register_pacemark() {
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$1"
}

finish_install() {
    local status=$?
    if [[ "$keep_stage" == true && ( -e "$stage/Pacemark.app" || -L "$stage/Pacemark.app" ) ]]; then
        printf 'Pacemark bundle retained at %s\n' "$stage/Pacemark.app" >&2
    elif [[ -n "$stage" ]]; then
        rm -rf "$stage"
    fi
    if [[ "$was_running" == true && "$can_relaunch" == true && -d "$target" ]]; then
      open "$target" || { [[ $status != 0 ]] || status=1; }
    fi
    exit "$status"
}

install_pacemark() (
    set -euo pipefail
    source_app=$1 target=$2 root=$3 cache_root=$4 bundle_id=$5
    cache="$cache_root/$bundle_id/org.sparkle-project.Sparkle"
    stage= was_running=false can_relaunch=true keep_stage=false backup=
    trap finish_install EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    stage=$(mktemp -d "$(dirname "$target")/.pacemark-install.XXXXXX")
    staged_app="$stage/Pacemark.app"
    ditto "$source_app" "$staged_app"
    verify_install_bundle "$staged_app"
    if ! expected_version=$(bundle_version "$staged_app"); then
        echo "Pacemark installation canceled. Could not read the build's bundle version." >&2
        exit 1
    fi

    cancel_sparkle_update "$bundle_id" "$cache"
    was_running=$(quit_pacemark "$target")
    # Catch helpers submitted while the old app was shutting down.
    can_relaunch=false
    cancel_sparkle_update "$bundle_id" "$cache"
    can_relaunch=true
    if [[ -e "$target" || -L "$target" ]]; then
      mkdir -p "$root"
      backup=$(mktemp -d "$root/$(date +%Y%m%d-%H%M%S).XXXXXX")
      can_relaunch=false
      # The exchange leaves the old app in staging. Preserve it if interrupted
      # before the backup move, including during the exchange itself.
      keep_stage=true
      exchange_bundles "$staged_app" "$target"
      mv "$staged_app" "$backup/Pacemark.app"
      keep_stage=false
    else
      can_relaunch=false
      mv "$staged_app" "$target"
    fi
    sleep 1
    cancel_sparkle_update "$bundle_id" "$cache"
    if ! installed_version=$(bundle_version "$target") || [[ "$installed_version" != "$expected_version" ]]; then
        printf 'Pacemark installation failed. Expected %s but found %s after installation.\n' \
            "$expected_version" "${installed_version:-no readable bundle version}" >&2
        if [[ -n "$backup" ]]; then printf 'Previous app backed up at %s\n' "$backup" >&2; fi
        exit 1
    fi
    can_relaunch=true
    register_pacemark "$target"
)

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    cd "$(dirname "$0")/.."
    case "${1:-}" in
      build) exec Scripts/build-app.sh ;;
      run)
        shift
        [[ -d Pacemark.app ]] || Scripts/build-app.sh
        exec open Pacemark.app --args "$@" ;;
      install)
        [[ -d Pacemark.app ]] || Scripts/build-app.sh
        install_pacemark Pacemark.app /Applications/Pacemark.app \
          "$HOME/Library/Application Support/Pacemark/Backups" "$HOME/Library/Caches" com.kezaer.pacemark ;;
      quit) quit_pacemark ;;
      *) echo 'Usage: pacemark.sh build | run [--demo scenario] | install | quit' >&2; exit 64 ;;
    esac
fi
