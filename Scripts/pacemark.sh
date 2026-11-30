#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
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

finish_install() {
    local status=$?
    if [[ -n "$stage" ]]; then rm -rf "$stage"; fi
    if [[ "$was_running" == true && -d "$target" ]]; then
      open "$target" || { [[ $status != 0 ]] || status=1; }
    fi
    exit "$status"
}

case "${1:-}" in
  build) exec Scripts/build-app.sh ;;
  run)
    shift
    [[ -d Pacemark.app ]] || Scripts/build-app.sh
    exec open Pacemark.app --args "$@" ;;
  install)
    [[ -d Pacemark.app ]] || Scripts/build-app.sh
    target=/Applications/Pacemark.app
    was_running=$(quit_pacemark "$target")
    stage=
    trap finish_install EXIT
    stage=$(mktemp -d /Applications/.pacemark-install.XXXXXX)
    ditto Pacemark.app "$stage/Pacemark.app"
    backup=
    if [[ -e "$target" ]]; then
      root="$HOME/Library/Application Support/Pacemark/Backups"
      mkdir -p "$root"
      backup=$(mktemp -d "$root/$(date +%Y%m%d-%H%M%S).XXXXXX")
      mv "$target" "$backup/"
    fi
    if ! mv "$stage/Pacemark.app" "$target"; then
      if [[ -n "$backup" ]]; then mv "$backup/Pacemark.app" "$target"; fi
      exit 1
    fi
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$target" ;;
  quit)
    quit_pacemark ;;
  *) echo 'Usage: pacemark.sh build | run [--demo scenario] | install | quit' >&2; exit 64 ;;
esac
