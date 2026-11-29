#!/bin/bash
# Debug run: build Debug first, then quit the running Debug copy (a second
# launch exits immediately — single-instance guard), then launch the new build.
set -euo pipefail

cd "$(dirname "$0")/.."

# Match only the Debug build (its own bundle id + DerivedData path) so an
# installed prod copy (com.k1studio.screenwright) keeps running.
BUNDLE_ID="com.k1studio.screenwright.debug"
PROC_PATTERN="/Debug/screenwright\.app/Contents/MacOS/screenwright"

kill_running() {
    if pgrep -fq "$PROC_PATTERN"; then
        echo "Quitting running screenwright (Debug)…"
        # "is running" guard: a bare tell would launch the app if it's not open.
        osascript -e "if application id \"$BUNDLE_ID\" is running then tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || true
        for _ in {1..10}; do pgrep -fq "$PROC_PATTERN" || break; sleep 0.3; done
        pgrep -fq "$PROC_PATTERN" && pkill -f "$PROC_PATTERN"
        echo "Done."
    fi
}

# --kill-only: just quit the running copy (e.g. right before Run in Xcode).
if [[ "${1:-}" == "--kill-only" ]]; then
    kill_running
    exit 0
fi

xcodebuild -scheme screenwright -configuration Debug build

kill_running

APP="$(xcodebuild -scheme screenwright -configuration Debug -showBuildSettings 2>/dev/null |
    awk -F' = ' '/ BUILT_PRODUCTS_DIR /{d=$2} / FULL_PRODUCT_NAME /{n=$2} END{print d"/"n}')"
echo "Launching $APP"
open "$APP"
