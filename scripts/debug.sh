#!/bin/bash
# Debug run: build Debug first, then quit any running screenwright (a second
# launch exits immediately — single-instance guard), then launch the new build.
set -euo pipefail

cd "$(dirname "$0")/.."

kill_running() {
    if pgrep -xq screenwright; then
        echo "Quitting running screenwright…"
        # "is running" guard: a bare tell would launch the app if it's not open.
        osascript -e 'if application id "com.k1studio.screenwright" is running then tell application id "com.k1studio.screenwright" to quit' 2>/dev/null || true
        for _ in {1..10}; do pgrep -xq screenwright || break; sleep 0.3; done
        pgrep -xq screenwright && pkill -x screenwright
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
