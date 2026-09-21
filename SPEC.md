# Screenwright — Product Specification

Native macOS screenshot & video capture app with a Liquid Glass UI. Capture a screenshot or recording, mark it up, export. Zero external dependencies — Apple frameworks only.

**Platform:** macOS 26+ (Tahoe) · Xcode 26.2 · Swift 5 (MainActor default isolation)
**Frameworks:** SwiftUI, ScreenCaptureKit, AVFoundation/AVKit, Core Graphics, AppKit (NSPanel, NSSavePanel, NSBitmapImageRep)

This spec is organized **by module**. Each module states its rules directly, then explains *why* the UX is shaped that way. It deliberately avoids exact color values and pixel-perfect token tables — those live in the code. What matters here is behavior, layout intent, and rationale.

---

## Launcher

The launcher is one compact 520pt-wide layout surfaced two ways: a `WindowGroup` window (dock mode) and a menu-bar popover (menu-bar mode). Three titled sections stacked vertically in a chromeless window.

**Rules**
- Three sections, each with a hand-drawn-style highlighted title: **Screenshot** (yellow), **Video** (orange), **Tools** (green).
- Screenshot and Video are each a **segmented row of 4 cells** divided by hairlines: `Area · Full/Screens · Window · App`.
- The second cell is **Screens** (multi-display picker) when more than one display is connected, otherwise **Full** (capture the main display directly). Re-evaluated live on display change.
- The Video row reuses the **same glyphs** as the Screenshot row, each with a record dot in the bottom-right corner — the genuine `.badge.record` symbol variant where SF Symbols has one, a hand-matched replica (`RecordBadge`) elsewhere, with the base glyph knocked out under the dot just like the real variants.
- Tools section holds **Draw**, **Import** (one file picker for images *and* videos, routed by extension to the right editor), and **Share** (the Cloudinary drop-to-upload window), with the last cell empty to keep the same 4-column rhythm as the rows above.
- **No window chrome.** The traffic lights are hidden; plain **✕** (close, top-left) and **⚙** (settings, top-right) icons stand in, tucked into the top corners title-bar style on their own strip above the content. Only the visuals are gone — Esc and ⌘W still close the launcher.
- Every cell and corner icon shows a **hover wash** — a `primary`-tinted highlight (darkens in light mode, lightens in dark), drawn as an inset rounded pill inside segmented cells so it doesn't clash with the row's corners.
- **Summon is display-mode aware.** In menu-bar mode the global shortcut shows the popover (anchored to the status item, always on the current Space); in dock mode it summons the window, which joins all Spaces so it appears on the current desktop instead of switching to one. After a capture, dock mode drops the launcher window *behind* the new editor and brings it back to the front when the last editor closes (a dock-icon click does the same when neither launcher nor editor is visible); menu-bar mode leaves the popover dismissed and keeps the window hidden. The popover makes its own window key on show — activating the app alone re-keys its previous key window, yanking focus to that window's display.

**Why**
- Capture is a *frequent, low-deliberation* action — the launcher must read in one glance and be one click deep. Grouping by output (screenshot / video / tools) and giving each the same four-verb vocabulary (Area, screen, Window, App) means the user learns the layout once and applies it everywhere; the Video row wearing the Screenshot glyphs plus a record dot keeps that verb→glyph pairing one-to-one across sections. File import isn't a capture, so Import lives with the Tools.
- Swapping the second cell between Full and Screens avoids a useless "pick from one screen" step on single-display Macs while still exposing multi-display capture when it's actually useful.
- Keeping the Draw cell aligned to the same grid (rather than a full-width button) preserves the visual grammar even though the section has one action — consistency over density.
- The popover is the canonical launcher in menu-bar mode because it structurally can't strand the user on another desktop, and because re-showing the persistent window would drag focus back to the Space it first opened on. Editors, by contrast, are pulled to *your* current desktop on open (see [Multi-window & Spaces](#multi-window--spaces)).
- The launcher is a transient tool palette, not a document — minimize and zoom mean nothing, so the traffic lights are noise; hiding them and standing in quiet corner icons keeps the window all-content. One layout wrinkle earns a rule: a hidden title bar still *reserves* its ~32pt safe area, and the window's ideal height always includes that reservation — so the content must *respect* the safe area (the strip is the top gap; only the ✕/⚙ layer ignores it). Ignoring it for the whole launcher moved the content up but left the reservation as a dead band at the bottom, which `.windowResizability(.contentSize)` then enforced. The popover has no safe area, so it passes a fixed `topInset` to reproduce the strip.

---

## Screen Capture (Screenshots)

Five sources, all producing a `ScreenshotProject` (a `CGImage`) that opens in the annotation canvas.

### Area capture

**Rules**
- A borderless full-screen overlay panel (`.screenSaver` level) drops a dark scrim with a crosshair cursor and a bottom hint ("Drag to select · Esc to cancel").
- Drag defines a rect; the selection becomes a clear cutout with an accent border, and a live `W×H` dimension capsule appears below it. Hint switches to "Release to capture".
- Release **fires capture immediately** if the selection meets a 32×32 minimum — no confirm button.
- Esc cancels at any time. Switching capture modes dismisses any lingering overlay first.
- The overlay survives app deactivation (`hidesOnDeactivate = false` — the NSPanel default would hide it when the menu-bar popover closes a beat after summon) and, after activating the app, makes the panel under the pointer key itself — activation alone re-keys the app's previous key window, dragging focus to that window's screen.

### Full / Screens

**Rules**
- **Full** captures the main display after a 200ms delay (lets the launcher hide so it isn't in the shot).
- **Screens** opens a display picker grid showing live thumbnails per display, with name and resolution; click one to capture it.

### Window

**Rules**
- A grid of live window thumbnails from `fetchOpenWindows()`.
- System chrome is filtered out (Dock, WindowManager, SystemUIServer, Control Center, Notification Center, Spotlight, LoginWindow, Finder); only `windowLayer == 0` windows shown.
- Click a thumbnail to capture that window.

### Application

**Rules**
- A grid of running apps (icon, name, window count) that have at least one capturable window; Screenwright itself and system chrome are excluded.
- Capture composites **all** of the app's layer-0 on-screen windows on the display hosting most of their area, on a clear background with window shadows ignored, then crops to the **alpha bounding box** of the rendered pixels plus 16pt of transparent padding.
- The content filter includes those *windows*, not the application — an app-level include would also draw the app's status-item and menu-bar windows at the top of the display.

### Import (file picker)

**Rules**
- Lives in the **Tools** row, not the capture rows: one `NSOpenPanel` (single selection) accepting both image (PNG/JPEG/HEIC/TIFF/BMP/GIF/WebP) and video types, routed by extension — image → annotation canvas, video → video editor.

**Why (all sources)**
- Area selection commits on release because a confirmation step on a gesture the user already completed is pure friction — the drag *is* the confirmation. The 32×32 floor prevents accidental click-throughs from producing a useless 1px capture.
- The dark scrim + clear cutout is the universal "snipping" idiom; users recognize it instantly and the live dimension readout supports pixel-precise framing without a separate inspector.
- The launcher-hiding delays exist so the tool never captures its own UI — the app must be invisible in its own output.
- App capture crops from what was actually rendered (pixel alpha), not `SCWindow` frame math — frame-based cropping mis-mapped coordinate spaces and cut off window tops. Pixels are truth regardless of display arrangement or resolution scaling, and the clear background makes the bounding box exact.
- The menu-bar popover is the hostile summon path: its dismissal deactivates the app mid-show (which silently hid the overlay — the "Area does nothing" bug), and re-activation hands key back to the last key window on whatever display it lives on. Both fixes exist so capture starts — and keeps keyboard focus — where the user invoked it.

---

## Annotation Canvas

The core editing surface, shared by screenshots and (in adapted form) the video editor and draw-on-screen overlay. Resizable window, ~960×680 default: full-width toolbar on top, zoomable canvas center, status bar bottom.

**Rules**
- **All annotations are stored in image-space (pixel) coordinates.** The view model maps to/from view coordinates per frame via `toImagePoint` / `toViewPoint`.
- Canvas always fills the viewport; the image is centered when smaller than the viewport, scrollable when larger. A checkerboard behind the image signals transparency.
- Annotations may be drawn **beyond** the image edges and remain visible and exportable.
- Rendering uses a single SwiftUI `Canvas` — not one view per annotation — laid out at the *viewport* size and slid with the scroll offset, never at the full zoomed content size. The checkerboard is one tiled fill with its pattern origin pinned to the image rect.
- Default tool is **Arrow**.

**Zoom**
- Opens fit-to-window (48pt padding) but never above 1.0 — never zoom *into* a small image on open.
- Pinch zoom 0.1×–8.0×; status-bar −/+ steps (0.25), Fit, and 1:1 buttons; monospaced % readout.
- ⌘+scroll zooms too — a local scroll-wheel monitor (SwiftUI has no scroll-wheel event) that consumes the event so the enclosing ScrollView doesn't pan.
- Every zoom path routes through one anchor-preserving rescale: the content point under the cursor (viewport center, for the buttons) stays put.

**WYSIWYG**
- Stroke widths, font sizes, arrowhead sizes, and shadows are all multiplied by the current zoom scale so the canvas at any zoom matches the 1× export exactly.

**Why**
- Image-space storage is the keystone decision: it makes annotations resolution-independent and zoom-independent. Resize the window, zoom in, export at 3× — the geometry is stable because only the *mapping* changes, never the stored data.
- Allowing overflow drawing means a user can point *at* something just off the edge (an arrow into the image) without fighting a clipping boundary; the export grows to include it.
- Opening at fit-but-never-zoomed-in respects the source: a small icon shouldn't blast to full screen and look broken; a huge screenshot should fit so the user sees the whole thing first.
- A single Canvas keeps drawing smooth with dozens of annotations, where per-annotation SwiftUI views would thrash layout. Keeping its layout viewport-sized matters just as much: layers laid out at the zoomed content size grow their raster backing with zoom² and re-render every frame, which made deep zoom lag — the same reason the checkerboard is one tiled fill rather than per-tile path fills.
- Anchored zoom is what makes ⌘-scroll usable: a zoom that recenters loses the very detail the user aimed the cursor at.

---

## Annotation Tools

Toolbar order: Select, Arrow, Line, Brush, Rectangle, Ellipse, Blur, Text, (Crop — video only). Then color, stroke width, undo, redo, clear-all, export.

**Rules — shapes (Arrow, Line, Rectangle, Ellipse)**
- Drag to draw. **Shift** constrains: 45° snap for arrow/line, perfect square/circle for rectangle/ellipse.
- Stroke only, no fill, with a drop shadow for legibility over busy backgrounds; round caps on lines.
- 50% opacity while dragging (live preview); discarded if under ~4px.
- **Arrow** uses a *filled triangle* head whose length scales with the arrow's length, clamped to stroke-width multiples — one shared helper feeds the canvas, video overlay, and exporters. The shaft is shortened to meet the head's base. Shadow is applied to the shaft only — the filled head is drawn shadowless to avoid an internal shadow seam.

**Rules — Brush**
- Freehand polyline: drag samples points into `Annotation.points` (image-space); rendered as a round-capped, round-joined stroke.
- Bounding box derived from the path, not endpoints.

**Rules — Blur / Mosaic**
- Drag a rect; on release the underlying pixels are sampled into a mosaic. Shift = square.
- **Always renders beneath every other annotation** (two-pass: blur first, everything else on top).
- Drag preview is a cheap gray scrim — no pixel sampling until release.

**Rules — Text**
- Click to place an input field at the click point; double-click existing text (from Select or Text tool) to edit it.
- Enter inserts a newline; Esc or click-outside commits; empty commit on an existing annotation deletes it.

**Why**
- Stroke-only shapes with shadows are the markup convention for "highlight this region" — a fill would obscure the very content being annotated, and the shadow keeps thin strokes readable over both light and dark screenshots.
- The arrow's filled head reads as a deliberate pointer rather than a "less-than" sign of two lines; shortening the shaft and dropping the head's shadow are the two details that separate a clean arrow from an amateur one. Scaling the head with the arrow's length keeps short arrows from being swallowed whole by their own head — and the one shared helper is what keeps hit-tests, selection bounds, and exports agreeing on where the head is.
- Brush exists for circling/scribbling where a rigid shape is too stiff; storing raw sampled points (not a smoothed curve) keeps it faithful to the gesture and cheap to render and hit-test.
- Blur is for *redaction*, so it must sit under other marks (you annotate the censored region, not behind it) and must be opaque — see the irreversibility note below.

### Blur irreversibility

**Rules**
- Mosaic is computed by drawing the cropped region into a tiny `cols×rows` context (block ≈ `max(8, strokeWidth*2)`), reading averaged block colors, and storing them. Sampling uses opaque alpha (`noneSkipLast`) so blocks can't bleed the original through.
- Block colors are cached per annotation; rebuilt on undo/move/resize, evicted on delete.
- Undo removes the whole blur (revealing the original); there is no partial reveal of a committed blur.

**Why**
- Redaction has to be *trustworthy*. Opaque sampling and a covering render mean a shipped screenshot genuinely hides the data — a semi-transparent blur that leaks pixels is a privacy bug, not a style choice. The cache exists purely so this guarantee doesn't cost a CGContext allocation every frame.

---

## Selection & Resize

**Rules**
- Select tool: click hits the topmost annotation (reverse draw order) within a hit pad of `12 + strokeWidth/2`; click empty space deselects.
- Selected (and hovered) annotations show a dashed accent outline covering the full stroke-padded bounds; hovered-not-selected at 60% opacity.
- Cursor: open hand over an annotation, closed hand while moving, type-appropriate cursor over a resize handle.
- Resize handles (blue dots): 2 endpoints for arrow/line, 8 for rect/ellipse/blur, custom overlay for text. 8px minimum dimension on box resize.
- Move and resize each take an undo snapshot before they begin; resizing a blur rebuilds its mosaic.
- Delete/Backspace removes the selection.

**Why**
- A generous hit pad matters because annotation strokes are thin — users aim at the *thing*, not its 2px outline. Reverse-order hit testing matches the visual z-order so you always grab what's on top, the thing you can see.
- Distinct hover vs. selected states and direction-specific cursors make a freeform canvas feel like direct manipulation rather than a guessing game about what's grabbable.

---

## Undo / Redo

**Rules**
- Snapshot-based: every mutation pushes the full `[Annotation]` array before changing it. Undo and redo stacks each cap at 50; a new mutation clears the redo stack.
- Mosaic cache is rebuilt after undo/redo.
- **Clear All** (trash button) confirms via dialog, snapshots, then wipes — and is itself undoable.

**Why**
- Full-array snapshots are dead simple and bulletproof for a canvas with a modest annotation count — no per-operation inverse logic to get subtly wrong. The 50-cap bounds memory without users ever realistically hitting it. Making Clear All undoable removes the fear from a destructive button.

---

## Screenshot Export

**Rules**
- Cmd+E opens a small sheet: **Format** (JPEG default / PNG) and **Scale** (1×/2×/3×) as segmented glass pickers. No filename field here.
- On confirm the sheet dismisses, then after ~400ms `NSSavePanel.runModal()` opens from the parent (filename editing happens there). Defaults to `~/Downloads`, `screenshot-<date>.<ext>`, JPEG at 0.9.
- On save, Finder reveals the file.
- **Dynamic bounds:** output = union of the image rect and all annotation bounds (padded for stroke/arrowheads). Overflow marks are included; empty area beyond the image is transparent. Rendered via `CGContext` + `NSBitmapImageRep`, flipped to top-left origin.

**Why**
- Filename lives in the system save panel, not the sheet, because that's where macOS users expect to name and place a file — duplicating it would be redundant and create a "which name wins?" ambiguity. The 400ms gap is a hard-won workaround: presenting `NSSavePanel` from inside a dismissing sheet causes window-hierarchy conflicts, so we wait for the sheet to fully leave.
- Dynamic bounds honor the WYSIWYG promise — an arrow you drew pointing off-frame must survive into the file, not get silently clipped to the original capture rect.

---

## Video Recording

**Rules**
- Sources mirror screenshots: Area, Full/Screens, Window, Application (records the display with only that app's windows drawn — app-level include, so dialogs it opens mid-recording still appear). Uses ScreenCaptureKit `SCStream` + `SCRecordingOutput`.
- Picking a source **arms** the session rather than recording immediately. Lifecycle is a phase: `armed → countdown(3→2→1) → recording → paused`. **Start** (green) begins the countdown; capture starts when it reaches zero. The countdown is a Settings toggle (default on) — off means Start records immediately.
- A floating HUD panel (non-activating, draggable, top-center) reflects the phase: *armed* shows a green Start + cancel; *countdown* shows the number; *recording* shows a pulsing red dot, SF Mono timer, pause/resume, red stop. The HUD floats **above** the area scrim so it stays readable/clickable.
- The **menu-bar item mirrors the same phase** and can drive it: idle = app icon (opens launcher), armed = Start, countdown = number, recording = Stop. It reverts to idle the moment the session ends, driven by an explicit phase-change notification the coordinator posts on every transition.
- One shared `RecordingCoordinator` owns the session for all entry points and the menu bar. A single teardown hides the HUD and clears state on *every* end — stop, self-finish, or error.
- **Every app window is excluded from the recording** via `SCContentFilter(excludingApplications:...)`.
- Area recording: hide the overlay, wait ~150ms so it leaves the compositor, then start. Output dimensions forced **even** (encoder requirement). sRGB color space for accurate, non-washed-out color.
- Clicks are recorded during full-screen/display/area/application capture (position + time, normalized) for optional ripple playback in the editor — see [Video Editor](#video-editor). Nothing is drawn on screen; the raw file is untouched.
- Stop → HUD hides → video editor opens with the result.

**Why**
- A non-activating, always-excluded HUD is the whole trick to a screen recorder: the controls must float above everything yet never appear in the recording and never steal focus from the app being demonstrated. The 150ms area delay and even-dimension forcing are concrete failures-made-rules — skip them and you record the selection scrim, or the encoder rejects odd dimensions.
- The arm→Start→countdown flow makes recording the one deliberate capture (screenshots stay instant): the user gets a beat to prepare, and the countdown is visible on both surfaces they might be looking at. Centralizing in a coordinator is what lets the menu-bar item — which lives in the app delegate with no SwiftUI environment — start and stop the same session the launcher armed. Keying every control off the `phase` (not a never-reset `isRecording` flag) is why nothing gets stuck showing Stop after the recording ends — and the status item redraws on explicit coordinator posts because the `withObservationTracking` re-arm chain proved lossy on the final transition.

---

## Video Editor

A `VSplitView`: preview + transport on top (canvas ≈ 75% of window height, min 400pt), timeline on bottom (min 120pt). 1080×760 default.

**Rules — preview & transport**
- `AVPlayerView` sized to the video aspect ratio over a neutral background; the annotation canvas overlays it for drawing. Default tool: Arrow. Blur is disabled here.
- Transport (grouped in glass): skip-to-start, play/pause, skip-to-end; monospaced `M:SS.CC / M:SS.CC` timecode; volume slider.
- Playback auto-stops at the trim end; pressing play when outside the trim range jumps to trim start first. `isPlaying` is driven solely by the periodic time observer, never toggled directly.

**Rules — timeline**
- One shared `ScrollView`; 3-column grid `[80pt label][flex timeline][80pt spacer]` so the video row, time ruler, and every annotation row stay aligned.
- Video row: 16-thumbnail strip with trim handles and playhead line. The time ruler above (`M:SS.CC` ticks) is the **scrub strip**: it carries the playhead knob, dragging anywhere on it moves the playhead (clamped to the trim range), and a time tooltip rides above the knob while scrubbing from either surface.
- Trim handles move by drag **delta** (never snap to the pointer), hit-test to the *nearest* handle, and draw clamped a few points inward so they stay fully visible and grabbable at 0/duration. In the video row, the top strip near the playhead always scrubs — the playhead often rests exactly on a trim handle.
- One annotation row per annotation (20pt pitch): grip + type icon (annotation's color) · draggable/resizable time bar · delete. Selected row's bar is more opaque.
- **List order is reversed from the array** — top of list = frontmost on canvas. New annotations appear on top.

**Rules — drag-to-reorder (z-index)**
- No array mutation during drag — only visual offsets; `ForEach` keyed on UUID. Proposed index = `round(translation / rowPitch)`; other rows spring aside. One `remove`+`insert` on drop.

**Rules — crop (toggle, independent of tool)**
- Crop rect is normalized 0–1 relative to the **video content frame** (aspect-fitted, never the letterbox bars).
- Three states: **Editing** (scrim + border + thirds grid + 8 handles + dimension; move/resize; 5% min), **Preview** (scrim + border + dimension, annotations interactive — shown when a tool is picked while crop is on), **Indicator** (dashed border only, non-interactive, when crop is applied but inactive).
- Annotations stay visible under the crop overlay in all states. Crop is applied at export.
- No dedicated clear control — crop never adds window chrome. Dragging the edges back to full frame counts as "no crop" (`isCropApplied` has a 1% tolerance), and toggling crop off at full frame resets the rect to nil.

**Rules — text overlays**
- Each has text, start time, duration (default 3s), normalized position (default center). Rendered at export via `CATextLayer` with 0.2s fade in/out.

**Rules — click ripples**
- Clicks captured during recording replay as expanding-and-fading ripples at their recorded times. A toolbar toggle (shown only when the recording has clicks) controls them; default on. Rendered in the preview `Canvas` off the current playback time and baked into export — the raw recording is never modified. Positions are normalized 0-1 (top-left), so they survive resolution and crop.

**Why**
- The shared 3-column grid is what makes the timeline trustworthy: a misaligned annotation bar would lie about *when* a mark appears. One scrollbar, one coordinate system.
- The ruler doubles as the scrub strip because the playhead spends its life parked on a trim handle (playback clamps into the trim range) — a surface that can *never* grab a handle beats hit-test tie-breaking. The knob and tooltip are SwiftUI overlays, not `Canvas` drawing, because Canvas clips to its bounds and would cut them off at the edges.
- Reversing list order so "top = front" matches how layer panels work everywhere — the thing on top of the list is the thing on top of the picture. Reorder uses pure visual offset + a single mutation on drop specifically to dodge the classic oscillation bug you get when you mutate the array mid-drag.
- Crop is a persistent toggle, not a tool, because users alternate between adjusting the frame and annotating within it — forcing a tool switch each time would break that rhythm. Mapping crop to the content frame (not the player bounds) keeps the rect from ever wandering into the black bars. Clearing by dragging the edges back out (instead of a title-bar button) keeps crop from becoming a second mode — activating it changes nothing outside the toolbar.
- Driving `isPlaying` from the time observer (not the toggle) keeps the button honest when playback stops on its own at the trim end.

---

## Video Export

**Rules**
- Cmd+E. Settings: Format (MP4/MOV), Quality (Low/Med/High/Max), editable filename. Defaults from Settings.
- `AVMutableComposition` applies the trim range (audio included if present).
- **Crop:** non-full-frame crop adjusts the composition `renderSize` to even cropped pixels; track transform composed with a crop translation (preserves rotation); forces highest-quality preset (fixed-resolution presets ignore custom `renderSize`). Annotation points are offset by the crop origin to map into cropped space.
- **Annotations** rendered as CALayers via `AVVideoCompositionCoreAnimationTool` (arrow = shaft + filled head, shapes = stroked, text = `CATextLayer`, blur = gray fill). Y flipped from SwiftUI top-left to Core Animation bottom-left. Time visibility via opacity keyframes at each annotation's start/end.
- **Click ripples** (when enabled) bake as `CAShapeLayer` + `CAAnimationGroup` (opacity + scale), one per click, time-anchored with `AVCoreAnimationBeginTimeAtZero + (clickTime − trimStart)`; crop-shifted and Y-flipped identically to annotations. The composition gates are extended so ripples bake even with no other overlays.
- Finder reveals the file.

**Why**
- The render is built so the exported file is exactly what the editor previewed: same trim, same crop, same marks at the same times. The crop-forces-highest-quality rule is a real AVFoundation gotcha — without it the custom render size is ignored and the crop silently doesn't apply.

---

## Sharing (Cloudinary)

Upload images/videos to Cloudinary for a shareable link, with one-click bulk revocation. Apple frameworks only — `URLSession` + `CryptoKit`, no SDK.

**Rules**
- **Credentials** (cloud name, API key, API secret) are entered in Settings → Sharing and stored in the **Keychain** (never UserDefaults). "Verify & Save" pings the Admin API (`/ping`) and only persists keys that authenticate.
- **Upload** is a signed multipart POST to `…/{image|video}/upload`. The signature is `SHA1(<signed params sorted "k=v" joined by &> + api_secret)`; signed params are `folder`, `tags`, `timestamp` only. Every asset is foldered **and** tagged `screenwright`.
- **Share points:** (1) a share button beside the export icon on the annotation canvas and video editor — uploads the WYSIWYG-baked asset; (2) a **Share** tool window (launcher → Tools) — drop or pick arbitrary files. Both copy the resulting link to the clipboard and confirm with a toast; the Share tool auto-copies on upload success.
- **Browse / revoke:** Settings → Sharing → **Browse All** opens a lazy thumbnail grid (`LazyVGrid` + `AsyncImage`, Cloudinary on-the-fly thumbnail transforms; videos show a JPEG poster) fetched live by tag. Per-tile copy-link + download. **Delete All** (red, prominent) deletes every tagged image and video via the Admin delete-by-tag API, then clears the local manifest.
- A non-secret **manifest** (public IDs + URLs) is kept in UserDefaults for the count shown in Settings; the grid and delete operate by tag (authoritative), not the manifest.

**Why**
- The tag is the load-bearing idea: it's both the organizing mark and the deletion key, so "stop sharing" can remove everything the tool ever uploaded — including assets a fresh install's manifest never recorded — without tracking them locally. Signing client-side (rather than an unsigned preset) is what makes in-app deletion possible at all, since delete needs the secret; keeping that secret in the Keychain is the cost. Auto-copy + toast collapses share to a single gesture, matching the app's "commit on the gesture" throughline.

---

## Draw on Screen

A full-screen annotation overlay for drawing directly on the live desktop (presentations, callouts). Entered from the launcher's **Draw** tool (multi-display → screen picker first) or a global shortcut.

**Rules**
- Two modes, toggled by **Esc**:
  - **Draw mode** (default): a borderless `.screenSaver` panel becomes key and captures the pointer; a dimmed backdrop; a centered "Drawing Mode" label surfaces the active tool + color; the toolbox is hidden. Screen-edge border is accent-colored.
  - **Normal mode** (after Esc): the canvas goes click-through so the desktop is usable again; a floating toolbox appears (and becomes key so its buttons/popovers are clickable); border turns green.
- **Double-Esc** (within 0.35s) exits entirely. The toolbox ✕ also exits; its pencil button returns to Draw mode; picking a tool jumps straight back to Draw mode.
- Reuses `AnnotationViewModel` over a transparent screen-sized image (image-space == screen points at scale 1). Blur tool hidden. Cmd+Z/Shift, Delete supported; text editing intercepts Esc to commit first.

**Why**
- The defining problem of drawing-on-desktop is the conflict between "capture every click to draw" and "let me actually use the apps underneath." Splitting into two explicit modes resolves it: draw mode owns the pointer, normal mode is fully click-through. The color-coded border (accent = drawing/armed, green = passive/safe) tells the user at a glance which mode owns their clicks — critical when the overlay is invisible-ish over a live screen.
- The toolbox is hidden in draw mode on purpose: while the canvas is eating clicks, a toolbox you can't click is just clutter, so we show the lightweight label instead and only materialize the real toolbox when clicks are free.
- Single Esc toggles, double Esc exits — a tiered escape so the common case (peek at tools, keep going) is one key and the exit is deliberate, not accidental.

---

## File Opening

**Rules**
- Three paths: Dock drag (`application(_:open:)`), `onOpenURL`, and the Tools → Import panel.
- Routing is by extension — images (png/jpg/jpeg/heic/tiff/bmp/gif/webp) → annotation canvas; videos (mov/mp4/m4v/avi/mkv) → video editor.
- AppKit→SwiftUI handoff goes through `NotificationCenter` (the delegate can't reach `@Environment(\.openWindow)` directly).
- `Info.plist` declares the types as `Viewer` / `LSHandlerRank: Alternate`. Multiple editor windows coexist.

**Why**
- `Alternate` rank is a courtesy: the app opens dropped files but never claims to be the system default for images/videos — it's a utility, not a replacement for Preview/QuickTime. Multiple coexisting windows let a user work several captures at once, which the UUID-keyed window groups make natural.

---

## Multi-window & Spaces

**Rules**
- Every editor-open (screenshot → canvas, video → editor, from any source or the file-open bridge) goes through `openEditorOnActiveSpace(matching:)`, not a bare `openWindow`.
- The helper snapshots existing windows, opens the new one, then on the next tick pulls the newly created window to the active Space (`.moveToActiveSpace` + `makeKeyAndOrderFront`) and restores normal behavior shortly after so the editor stays where the user leaves it.
- `.moveToActiveSpace` is a **landing-only flag**: beyond the timed removal, the app delegate strips it from any window that resigns key, so it can never outlive the landing.
- The launcher window joins **all** Spaces (`.canJoinAllSpaces`) from launch. It is a **Dock-mode surface**: every auto-show routes through one `showLauncherWindow`, which no-ops unless Dock is enabled and keeps exactly one launcher window (closing strays). It fires behind every editor open, in front when the last editor closes, and on a dock-icon click when neither launcher nor editor is visible — checked against those windows explicitly, since AppKit's `hasVisibleWindows` counts Settings. The reopen handler returns false after reusing the window, else SwiftUI spawns a duplicate.
- In menu-bar-only mode the window stays hidden (`applyDisplayMode` enforces it) and the popover is never auto-shown — only an explicit summon (status item / shortcut) opens it.
- **One instance only.** A second launch (`open -n`, a duplicated bundle copy) activates the running instance and terminates itself in `applicationWillFinishLaunching`, before any UI appears.

**Why**
- SwiftUI's `openWindow` puts a fresh `WindowGroup` window on the app's *origin* Space — the desktop the launcher first opened on — not the desktop the user is currently on. Capturing from another Space would then switch the user back to the origin desktop, stranding them away from the capture they just took. Pulling the new window to the active Space keeps capture where the user's attention already is. Removing `.moveToActiveSpace` after placement matters: editors are documents and should stay put once opened — if the flag lingers, every later focus-click teleports the editor to whichever display holds the active Space (multi-display, separate Spaces). The resign-key strip is the guarantee the timer can't give: a window can only be re-focused after it resigned key, so by then the flag is gone. The launcher is the opposite — it joins every Space outright, because a window already on the current desktop can never make macOS switch Spaces to focus it; the earlier `.moveToActiveSpace` approach had to be re-applied on every show, and any focus path that missed it switched desktops. The launcher returning on its own makes "close the editor, capture again" a zero-click loop in dock mode; gating every auto-show behind the Dock setting keeps menu-bar-only mode silent. Two live instances would mean two menu-bar items, two shortcut monitors, and two apps fighting over the one launcher window — a duplicate launch hands off to the existing instance instead.

---

## Settings

A tabbed window (~450×420), persisted via `@AppStorage` (except Cloudinary credentials, which live in the Keychain).

**Rules**
- **General:** Theme (System/Light/Dark, applied globally via `NSApp.appearance`, immediate); Display mode (Dock + Menu Bar toggles, at least one must stay on); global activation shortcut (default Cmd+Shift+S, ≥1 modifier required); **Permissions** — Screen Recording status dot + an **Activate** button that re-requests access (`CGRequestScreenCaptureAccess`) and falls back to opening the Privacy → Screen Recording pane when macOS won't re-prompt; status refreshes whenever the app becomes active.
- **Image:** default format (JPEG/PNG); JPEG quality slider (only when JPEG); mozjpeg indicator.
- **Video:** recording (frame rate 30/60, codec H.264/HEVC, show cursor, countdown before recording); export defaults (format, quality).
- **Sharing:** Cloudinary credentials (cloud name, API key, secret) with a verify-on-save ping; a "Shared Files" section with **Browse All** (gallery) and a red **Delete All** (revoke-by-tag). See [Sharing (Cloudinary)](#sharing-cloudinary).

**Why**
- Theme and dock/menu-bar visibility apply immediately and globally because a settings change the user can't see take effect feels broken. Forcing at least one of Dock/Menu Bar on prevents the user from making the app unreachable. Recording/export defaults live in Settings so the per-capture flow stays one-click — you configure once, then capture without dialogs.

---

## Design System (Liquid Glass)

This section is intentionally about *patterns and intent*, not color values.

**Rules**
- Tool/segment buttons live in `GlassEffectContainer` groups. Unselected = `.glassEffect(.regular.interactive())`; selected = `.glassEffect(.clear.interactive())` over an accent-filled shape with a white glyph. `glassEffectID` morphs the selection smoothly between buttons.
- Primary actions use `.glassProminent`, secondary use `.glass`. Toolbars/status bars use `.background(.bar)`. HUD and capsules use `.glassEffect(.regular, in:)`.
- Typography: system font throughout; **monospaced** variant for anything numeric that updates live (dimensions, timecodes, zoom %, stroke width) so digits don't jitter.
- Spacing on a 4pt grid (4/8/12/16/24/32/48/64).

**Why**
- Liquid Glass is the house style, but the rule that earns its keep is the *single, consistent selection treatment* — accent fill + white glyph + morphing glass — applied to every tool, segment, and picker. One learned signal for "this is active" everywhere. Monospaced numerics exist so live-updating values (a dragging dimension readout, a running timer) don't shift width and twitch. The 4pt grid keeps the dense toolbars from feeling arbitrary.

---

## Architecture Summary

- **State:** `@Observable` (Observation, not Combine). `AppState` (app-wide, projects keyed by UUID; holds the recording `phase`), `AnnotationViewModel` (per canvas — tools, annotations, undo/redo, mosaic, hit-testing, coordinate mapping, CG export), `VideoEditorViewModel` (player/trim/crop), `VideoAnnotationViewModel` (time-filtered annotations clamped to video bounds).
- **Recording:** `RecordingCoordinator.shared` orchestrates one session (arm/countdown/start/stop) for every entry point *and* the menu-bar item; owns the `VideoRecordingService` + `RecordingHUDController`, and posts `.recordingPhaseChanged` after every transition (the menu-bar item redraws on it). `ClickRecorder` logs click positions/times during capture for editor ripples.
- **Capture/export:** ScreenCaptureKit for capture/record; `CGContext`+`NSBitmapImageRep` for image export; `AVMutableComposition`+`AVAssetExportSession` for video.
- **AppKit bridges:** `NSPanel` for area selection, recording HUD, and the draw-on-screen overlay — anything that must float above all windows without stealing focus.
- **Windows:** UUID-keyed `WindowGroup`s; multiple editors coexist; `NotificationCenter` bridges the AppKit file-open delegate to SwiftUI's `openWindow`. All editor-opens route through `openEditorOnActiveSpace(...)` so new windows land on the user's current Space, not the app's origin Space; a single `showLauncherWindow` gates every launcher auto-show on the Dock setting and dedupes to one window (see [Multi-window & Spaces](#multi-window--spaces)). Sharing adds two singleton `Window`s (Share-to-Cloudinary, Shared-Files gallery).
- **Sharing:** `CloudinaryService` (actor — stateless signed upload / list / delete-by-tag) + `CloudinaryManager` (`@Observable` singleton — Keychain credentials, UserDefaults manifest, the bridge for views since the `Settings` scene has no `appState` environment) + a `Keychain` generic-password helper.

### Key decisions (the load-bearing ones)

1. **Image-space coordinates everywhere** — annotations are resolution/zoom/window-size independent; only the view mapping changes.
2. **Two-pass z-order** — blur drawn first, everything else over it, regardless of creation order, so redaction is always behind marks.
3. **Separated arrow rendering** — shaft with shadow + head without, to kill the internal shadow seam.
4. **Snapshot undo/redo** — full-array snapshots, 50-cap, redo cleared on mutation.
5. **NSPanel for float-over-everything UI** — selection overlay, HUD, draw overlay need `.screenSaver`/`.floating` levels and non-activating behavior.
6. **NSSavePanel after sheet dismissal (+delay)** — avoids window-hierarchy conflict.
7. **Mosaic cache** — pre-computed block colors so blur costs no per-frame CGContext.
8. **One viewport-sized Canvas** — a single canvas slid by the scroll offset, never laid out at the zoomed content size (raster backing grows with zoom² and lagged deep zoom); the video editor and draw-on-screen, which don't deep-zoom, keep `.drawingGroup()`.
9. **Stable drag-to-reorder** — visual offset + single mutation on drop avoids the oscillation bug.
10. **Zero external packages** — Apple frameworks cover all of capture, render, and export (Cloudinary too: `URLSession` + `CryptoKit`, no SDK).
11. **Tag-based sharing** — every Cloudinary upload is tagged `screenwright`; that tag is both the organizer and the one-click delete key, so "stop sharing" needs no local bookkeeping to be complete.
12. **Editors open on the active Space** — `openWindow` alone drops new windows on the app's origin desktop; a single `openEditorOnActiveSpace(...)` chokepoint pulls them to the user's current Space so capturing from another desktop never strands them.
13. **One recording coordinator, phase-driven** — a single `RecordingCoordinator.shared` runs the arm→countdown→record→stop lifecycle so the launcher, pickers, and the environment-less menu-bar item all drive (and reflect) the same session; controls key off the `phase`, never a sticky `isRecording`.
14. **Click ripples are post-processing, not capture** — recorded as data during capture, rendered non-destructively in the editor/export, so the raw file stays honest and the effect is toggleable and reversible.
15. **App capture crops from pixels, not window frames** — the target's windows render alone on a clear background and the crop is the alpha bounding box, sidestepping `SCWindow` frame coordinate-space traps entirely.

### Sandbox & entitlements

- App sandbox **on**. `ENABLE_USER_SELECTED_FILES = readwrite` for save/open panels. `com.apple.security.network.client` for Cloudinary (without it every `URLSession` call fails silently).
- `NSScreenCaptureUsageDescription` present; `CGRequestScreenCaptureAccess()` called at launch (Debug only). Debug builds reset TCC (`tccutil reset ScreenCapture` + `ListenEvent`) so the prompt reappears after a clean build — the reset also drops the app from the System Settings privacy lists entirely until it re-requests on the next launch.
- Cloudinary credentials are stored in the **Keychain**; leftover export/upload temp files are purged at launch.
