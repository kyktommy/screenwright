#!/bin/bash
# Post-build: clear stale "denied" TCC entries so the app can re-prompt on launch.
# The app calls CGRequestScreenCaptureAccess() on startup, which triggers a fresh
# system prompt if the entry was cleared.

set -euo pipefail

if [ "${CONFIGURATION:-}" != "Debug" ]; then
    exit 0
fi

BUNDLE_ID="${PRODUCT_BUNDLE_IDENTIFIER:-com.k1studio.screenwright}"

tccutil reset ScreenCapture "$BUNDLE_ID" 2>/dev/null || true
tccutil reset ListenEvent "$BUNDLE_ID" 2>/dev/null || true

echo "note: TCC reset for $BUNDLE_ID — app will re-prompt on launch"
exit 0
