# Screenwright

Native macOS screenshot & video capture app with a Liquid Glass UI. macOS 26+ / Xcode 26.2 / Swift 5. One Swift package (`mozjpeg.swift`, for JPEG export); everything else is Apple frameworks.

Full behavioral spec: [SPEC.md](SPEC.md). This file is the working brief: what exists, what bites, and the design direction to hold to.

## Build & Run

```bash
xcodebuild -scheme screenwright -configuration Debug build
scripts/debug.sh              # build + quit the running copy + relaunch
scripts/debug.sh --kill-only  # just quit the running copy (before Run in Xcode)
```

Open `screenwright.xcodeproj` in Xcode for full build/run/debug.

## Stack

- **UI:** SwiftUI with `@Observable` (Observation framework — not `ObservableObject`/Combine).
- **State:** `AppState` (app-wide), `AnnotationViewModel` (per canvas), `VideoEditorViewModel` / `VideoAnnotationViewModel` (per editor).
- **AppKit bridges (`NSPanel`):** area selection overlay, recording HUD, draw-on-screen overlay.
- **Capture/record:** ScreenCaptureKit (`SCStream`, `SCRecordingOutput`, `SCScreenshotManager`).
- **Export:** `CGContext` + `NSBitmapImageRep` (images); `AVMutableComposition` + `AVAssetExportSession` (video).
- **Sharing:** Cloudinary upload via `URLSession` + `CryptoKit` (signed POST, no SDK); credentials in Keychain, shared-asset manifest in `UserDefaults`. No third-party SDK.

## Features

- **Screenshot capture** — area (drag-select overlay), full display, multi-screen picker, window picker, application picker (all of an app's windows, tight-cropped), file import.
- **Video recording** — same capture sources (area / display / window / application); picking a source *arms* the session, then **Start** (in the floating HUD toolbox or the menu-bar item) runs a 3→2→1 countdown (a Settings toggle) before capture. Non-activating HUD with timer + pause/stop (green Start, red Stop); the menu-bar item mirrors the phase and can start/stop too.
- **Click ripples** — clicks are recorded (position + time) during full-screen/display/area capture and replayed as ripples, non-destructively: a toggle in the video editor shows them in preview and bakes them into export. Not baked into the raw recording.
- **Annotation canvas** — Select, Arrow, Line, Brush (freehand), Rectangle, Ellipse, Blur/mosaic, Text. Color + stroke width, snapshot undo/redo, clear-all. Pinch or ⌘-scroll zoom (0.1–8×) anchored under the cursor. Shared by screenshots, the video editor, and draw-on-screen.
- **Video editor** — trim, aligned annotation timeline with drag-to-reorder (z-index), ruler scrubbing with time tooltip, crop toggle, timed text overlays, click-ripple toggle, transport with trim-aware playback.
- **Draw on Screen** — full-screen overlay to draw on the live desktop; Esc toggles draw ↔ click-through, double-Esc exits.
- **Export** — images (JPEG/PNG, 1–3×, dynamic bounds that include overflow marks); video (MP4/MOV, quality presets, crop + annotations + text + click ripples baked in).
- **File opening** — Dock drag, `onOpenURL`, and the Tools → **Import** panel (one picker for images and videos); extension-routed to canvas or editor.
- **Cloudinary sharing** — share button on the canvas/editor uploads the WYSIWYG asset and copies the link; a **Share** tool (launcher → Tools) drops-to-upload arbitrary files (auto-copies the link); Settings → Sharing verifies credentials, browses all shared assets in a grid, and deletes every one **in one click** (by tag).

## Pitfalls

These are the non-obvious rules that, if broken, cause real bugs — most are scars from actual failures.

- **Annotations are stored in image-space (pixel) coordinates.** Never store view coords. Always map through `toImagePoint` / `toViewPoint`. This is what makes zoom, window resize, and high-scale export correct.
- **WYSIWYG scaling:** stroke widths, font sizes, arrowheads, and shadows must be multiplied by the zoom scale on canvas so they match the 1× export.
- **Canvas layers are viewport-sized and slide with the scroll offset — never laid out at the zoomed content size.** Content-sized layers grow their raster backing with zoom² and re-render every frame, which made deep zoom lag (that's why the screenshot canvas dropped `.drawingGroup()`; the video editor and draw-on-screen, which don't deep-zoom, keep theirs). Same scar, same fix for the checkerboard: one `.tiledImage` fill (cached tile per color scheme) with its origin pinned to the image rect so the pattern doesn't slide while panning — not per-tile path fills.
- **SwiftUI has no scroll-wheel event.** ⌘-scroll zoom is a local `NSEvent` monitor (`CommandScrollZoomCatcher`) that consumes the event (returns nil) so the enclosing `ScrollView` doesn't pan. Every zoom path — pinch, ⌘-scroll, stepper buttons, 1:1 — routes through one `setZoom(_:anchor:)` that keeps the content point under the anchor fixed via `scrollPosition.scrollTo`.
- **Exclude all app windows from recordings** via `SCContentFilter(...excludingApplications:...)`. The tool must never appear in its own output.
- **One recording session lives in `RecordingCoordinator.shared`.** All three entry points (launcher, screen picker, window picker) *and* the menu-bar item drive start/countdown/stop through it — a singleton because the menu-bar item lives in the `AppDelegate` with no `@Environment`. It owns the one `VideoRecordingService` + `RecordingHUDController`; the entry points only supply a `begin` closure and an `onFinished` (they still open the editor themselves, capturing `openWindow`).
- **Recording state is a `phase` (`armed → countdown(n) → recording → paused`), never a lingering `isRecording` bool.** `isRecording` is derived and always-true while a session exists; keying UI off it leaves a stuck Stop button. The menu-bar item redraws on `.recordingPhaseChanged`, posted by the coordinator after every transition — the previous `withObservationTracking` re-arm chain could miss the final change and leave a stuck Stop icon — and reverts to the app icon the instant `recordingState` becomes nil. A single `teardown()` hides the HUD on *every* end (stop button, self-finish, error) — not just the stop path.
- **The recording HUD floats above the scrim.** HUD panel is `.screenSaver`, one level above the recording overlay's `.screenSaver - 1`; otherwise the 35%-black scrim dims the toolbox the user must read/click during armed/countdown.
- **Click ripples are recorded, not baked live.** `ClickRecorder` logs `(time, normalized 0-1 top-left position)` via a global mouse monitor during full-screen/display/area/application capture (window capture records none — a moving window breaks the mapping; application capture stays display-sized, so the mapping holds). Times anchor to `markCaptureStarted()` (called right after `startCapture()`), not monitor-install, or ripples replay early. Ripples bake at export as `CAShapeLayer` + `CAAnimationGroup` (opacity+scale) exactly like timed text overlays — crop-shifted and Y-flipped the same way. Style lives in `ClickRippleStyle` (shared by editor preview + export).
- **Area capture/record needs the overlay gone first.** Hide the selection panel, then wait (~150ms record / ~200ms launcher-hide) before capturing — otherwise the dark scrim ends up in the shot.
- **`NSApp.activate` re-keys the app's previous key window — on *its* screen.** Any surface summoned from the menu bar must `makeKey()` itself after activating (the popover does; the area overlay keys the panel under the pointer), or focus yanks to whatever launcher/editor was key last, possibly on another display. The area overlay also sets `hidesOnDeactivate = false` — NSPanel defaults it to true, and the popover closing deactivates the app a beat after show, which silently hid the overlay (the "Area does nothing" bug).
- **Video pixel dimensions must be even.** Force even on crop/area output or the encoder fails.
- **App capture crops from rendered pixels, never `SCWindow` frames.** Frame-based crop math mis-maps coordinate spaces (window tops got cut off). The app's layer-0 windows render on a clear background with shadows ignored (`ignoreShadowsDisplay`), and the crop is the alpha bounding box + 16pt padding. The screenshot filter includes those *windows*, not the app — an app-level include also draws the app's status-item/menu-bar windows at the display top. Video app-recording keeps the app-level include (dialogs opened mid-recording must appear) at full display size.
- **`SCStreamConfiguration.backgroundColor` is `unowned(unsafe)`.** Assigning a freshly created `CGColor` dangles before the capture reads it — use the `.clear` singleton.
- **`NSSavePanel` must be presented from the parent after the sheet dismisses, with a ~400ms delay.** Presenting from inside a dismissing sheet causes window-hierarchy conflicts.
- **Crop forces `AVAssetExportPresetHighestQuality`.** Fixed-resolution presets silently ignore a custom `renderSize`, so the crop wouldn't apply.
- **Blur must be opaque and render under everything** (two-pass: blur first). It's redaction — a leaky or on-top blur is a privacy bug. Rebuild the mosaic cache on undo/move/resize.
- **Arrow = shaft-with-shadow + head-without-shadow**, shaft shortened to the head base. A single shadowed path produces an internal seam in the head. Head length comes from the shared `arrowHeadLength` (scales with arrow length, clamped to stroke-width multiples, in `Annotation.swift`) — the canvas, video overlay, and exporters must all use it or hit-tests, bounds, and exports diverge.
- **Drag-to-reorder mutates the array once, on drop.** During drag use visual offsets only and key `ForEach` by UUID — mutating mid-drag brings back the oscillation bug.
- **The playhead parks exactly on a trim handle** (playback clamps into the trim range), so scrubbing lives on the time ruler — a surface that can never grab a handle. Trim drags are delta-based (`initial + translation`, never snap-to-pointer) and hit-test to the *nearest* handle; handles draw clamped 4pt inward so they survive at 0/duration.
- **SwiftUI `Canvas` clips to its bounds.** The ruler's playhead knob and scrub tooltip are `.overlay`s, not Canvas drawing — drawn in-canvas they get cut in half at the timeline edges.
- **`Binding($someOptional)` force-unwraps on every read.** Nil-ing `cropRect` while the crop overlay animated out crashed the app. For any optional the UI can nil mid-teardown, hand-roll the binding with a safe fallback getter.
- **Coordinate origin flips:** image export and Core Animation video render flip Y from SwiftUI's top-left. Get this wrong and annotations render upside down or mirrored.
- **Video annotation list is reversed from the array** (top of list = frontmost). New annotations append to the array = appear on top.
- **Draw-on-screen mode/key-window dance:** in draw mode the canvas panel is key (captures pointer + Esc); in normal mode it's click-through and the toolbar panel becomes key. Don't collapse these — the whole feature depends on which window owns the click.
- **AppKit→SwiftUI file opening goes through `NotificationCenter`** because the app delegate can't reach `@Environment(\.openWindow)`.
- **Cloudinary needs the `com.apple.security.network.client` entitlement.** The app is sandboxed; without it every `URLSession` call fails silently. New scars from this feature:
  - **Every upload is tagged + foldered `screenwright`** — that tag *is* the delete mechanism. Stop-sharing deletes by tag (image + video resource types), so it catches assets the local manifest never saw. Never drop the tag.
  - **Signed-upload signature** = SHA1 of the signed params sorted alphabetically and joined `k=v&…`, with the API secret appended. Sign only `folder`, `tags`, `timestamp` — not `file`/`api_key`. Get the sort or the param set wrong and Cloudinary rejects with a 401.
  - **Secrets in Keychain, never UserDefaults.** Only the non-secret manifest (public IDs + URLs) goes in UserDefaults.
  - **The `Settings` scene has no `appState` environment**, so sharing state is the `CloudinaryManager.shared` singleton, not an `@Environment` object.
  - **Drag-export is eager for images, lazy for video.** Images generate the file up front and drag via `NSItemProvider(contentsOf:)` so they drop into *any* app (Chrome, WhatsApp); video stays lazy (`registerFileRepresentation`) so the slow export doesn't freeze the drag.
- **Temp files are purged at launch** (`purgeTempFiles()` in the app delegate). Drag-export and upload write to the sandbox temp dir and never self-clean; clearing on launch is safe because no projects are open yet.
- **New editor windows must be pulled to the active Space, or capture strands the user.** SwiftUI's `openWindow` places a fresh `WindowGroup` window on the app's *origin* Space (where the launcher first opened) — so capturing from another desktop switches you back there. Every editor-open routes through `openEditorOnActiveSpace(matching:)`, which snaps the new window to the active Space with `.moveToActiveSpace` then removes it so the window afterwards stays put. The timed removal alone isn't enough: a lingering flag teleports the editor to whichever display holds the active Space on *every* later focus-click (multi-display, separate Spaces), so the app delegate also strips `.moveToActiveSpace` from any window that resigns key — a window can only be re-focused after resigning, so the flag is guaranteed gone by then. The launcher window instead joins *all* Spaces (`.canJoinAllSpaces`) at launch — a window already on the current desktop can never make macOS switch Spaces to focus it, whereas `.moveToActiveSpace` had to be re-inserted on every show and any focus path that missed it switched desktops.
- **The launcher window is a Dock-mode surface; nothing auto-shows in menu-bar-only mode.** Every auto-show goes through one global `showLauncherWindow`, which no-ops unless Settings ticks Dock and keeps exactly one launcher window (closing strays). It fires behind every editor open (inside `openEditorOnActiveSpace`), in front when the last editor closes, and on a dock-icon click when neither launcher nor editor is visible — checked against those windows explicitly, because AppKit's `hasVisibleWindows` counts Settings and would swallow the click. The reopen handler must return *false* after reusing the window or SwiftUI spawns a duplicate launcher. In menu-bar-only mode `applyDisplayMode` keeps the window hidden (the popover *is* the launcher, shown only by explicit summon); the global shortcut shows the popover.
- **A hidden title bar still reserves a ~32pt top safe area, and the window's ideal height always includes it.** Never `.ignoresSafeArea` the whole launcher: content moves up into the strip but the reservation stays in the ideal height and surfaces as a dead band at the *bottom* — and `.windowResizability(.contentSize)` enforces that inflated ideal, so `setContentSize` can't fix it. The content layer *respects* the safe area (the strip is the top gap); only the ✕/⚙ layer ignores it. The popover has no safe area and passes `LauncherView(topInset: 32)` instead. When a layout change shrinks the launcher, delete the stale `NSWindow Frame launcher-AppWindow-1` default — macOS restores saved frames without re-clamping to the new ideal, masking the fix. Traffic lights are hidden via `standardWindowButton(_:)?.isHidden` — visuals only, the `.closable` mask stays so Esc/⌘W still work; custom ✕/⚙ icons in the top corners stand in.
- **Only the `rectangle.*` capture glyphs have a genuine `.badge.record` SF Symbol.** The Video row reuses the Screenshot icon set: Area/Full use the real badged variants, the rest go through `RecordBadge`, which knocks the base glyph out under a `circle.inset.filled` dot (15pt heavy) matched by eye to the genuine badge. Don't "simplify" it to `record.circle` — its ring is visibly thinner than the real badge.
- **Only one instance runs.** `applicationWillFinishLaunching` terminates a second launch (`open -n`, a duplicated bundle) after activating the existing instance. Dev scar: Run in Xcode while a copy is already open builds fine and exits immediately — quit the running copy first.

## Public Repo Safety

This repo is public (or may become so) — every commit is permanent and world-readable. Check before every commit:

- **No secrets, ever — code, docs, tests, or commit messages.** Cloudinary credentials are entered at runtime and live in the Keychain; signing/notarization material (`.p12`, `.p8`, key IDs, issuer IDs) comes from GitHub Actions secrets or env vars (`release.yml`, `scripts/release.sh`). Never hardcode one, never paste a real value as an "example" — use `<placeholder>`.
- **Never commit:** `.env*`, `*.p12`, `*.p8`, `*.mobileprovision`, `*.cer`, `Local.xcconfig`, `xcuserdata/`, `build/`, `graphify-out/`. If a new kind of local/secret file appears, add it to `.gitignore` in the same change.
- **No personal data:** no absolute `/Users/<name>/…` paths (use repo-relative paths or `$HOME`), no private emails, no internal hostnames or URLs.
- **No real captures as fixtures.** Screenshots/recordings of a real desktop leak whatever was on screen. Anything under `references/` or in docs must be synthetic or cropped to the app's own UI.
- **Commit with the personal email in this repo's `git config user.email`**, never a work address. Don't override it with `--author` or `-c user.email`.
- **The Apple team ID stays local.** `DEVELOPMENT_TEAM` lives in the gitignored `Local.xcconfig`, pulled in by the tracked `Signing.xcconfig` via `#include?`. Never write it back into `project.pbxproj` — if Xcode's Signing tab re-adds a `DEVELOPMENT_TEAM` line there, delete it before committing.
- **Third-party content keeps its license** (e.g. `.agents/skills/swiftui-expert-skill/LICENSE`); don't vendor code without one.
- **A leaked secret is leaked for good.** Deleting it in a later commit doesn't help — rotate the credential first, then tell the user so history can be rewritten.
- **Before staging, scan the diff:** `git diff --cached | grep -nIiE 'secret|token|password|api[_-]?key|PRIVATE KEY|/Users/|DEVELOPMENT_TEAM'` — every hit must be a variable name or placeholder, never a value.

## UX Direction

The throughline: **capture is frequent and low-deliberation; markup is deliberate; the tool itself is invisible.** Optimize accordingly.

- **One glance, one click to capture.** The launcher groups by output (Screenshot / Video / Tools) with the same four-verb vocabulary (Area · Screen · Window · App); the Video row wears the same glyphs as Screenshot plus a record dot bottom-right, and file import is a Tools verb (**Import**), one picker for both media. Don't add steps to the capture path; push configuration into Settings. The launcher is chromeless — traffic lights hidden, quiet ✕/⚙ corner icons — and lives on every Space so summoning it never switches desktops. In dock mode it returns on its own — behind each new editor, in front when the last editor closes; menu-bar-only mode never auto-shows anything.
- **Commit on the gesture.** Area selection fires on release — no confirm button. The drag is the confirmation.
- **Recording is the one deliberate capture: arm, then Start on a countdown.** Screenshots fire immediately, but a recording gives the user a beat to get ready — picking a source arms it, Start (HUD or menu bar) runs 3→2→1 (a Settings toggle for instant starts), then it records. Green = go, red = stop, one consistent pair across HUD and menu bar. Ripples are post-processing, never baked into the raw file — the recording stays honest and the effect stays reversible in the editor.
- **WYSIWYG is a promise.** What's on the canvas is what exports, including marks drawn past the image edge (dynamic bounds). Never silently clip.
- **The app never appears in its own output.** Windows excluded from recordings; launcher hidden before capture.
- **Direct manipulation.** Generous hit pads, distinct hover/selected states, direction-specific cursors. Users aim at the thing, not its 2px outline.
- **One consistent "active" signal everywhere** — accent-filled shape + white glyph + morphing glass — for every tool, segment, and picker. Monospaced numerics for any live-updating value so digits don't jitter.
- **Mode clarity when clicks are ambiguous.** Draw-on-screen color-codes its border (accent = drawing/armed, green = passive/click-through) and hides controls you can't use in the current mode.
- **A tool never grows window chrome.** Activating crop changes nothing outside the toolbar; clearing it is dragging the edges back out, not a title-bar button. Escape hatches live on the same surface as the tool.
- **Destructive actions are reversible.** Clear-all confirms and is undoable; the only deliberate one-way action is committed blur (by design — it's redaction).
- **Sharing is one gesture, and reversible in bulk.** Drop into the Share tool → upload → link auto-copied (toast confirms). Sharing is opt-in (credentials required) and fully revocable: one "Delete All" removes everything Screenwright ever uploaded.
- **Match the platform.** Filenames in the system save panel, `Alternate` file-handler rank (a utility, not a Preview replacement), immediate theme/visibility changes, 4pt spacing grid.
- **Styling lives in code, intent lives in [SPEC.md](SPEC.md).** When changing UI, preserve the *pattern* (glass treatment, selection signal, grid) rather than inventing one-off colors.
