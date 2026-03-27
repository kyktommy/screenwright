# Screenwright -- Product Specification

## Overview

Screenwright is a native macOS screenshot and video capture application with a Liquid Glass UI. It provides four screenshot capture modes (fullscreen, area selection, window picker, file import), a full annotation canvas with seven drawing tools, and a video recording/editing pipeline with timeline trimming and text overlays. The app uses zero external dependencies -- Apple frameworks only.

## Target Platform

- **OS:** macOS 26+ (Tahoe)
- **IDE:** Xcode 26.2
- **Language:** Swift 5, MainActor default isolation
- **Frameworks:** SwiftUI, ScreenCaptureKit, AVFoundation, AVKit, Core Graphics, AppKit (interop for NSPanel, NSSavePanel, NSBitmapImageRep)
- **Dependencies:** None. All functionality is built on Apple frameworks.

---

## User Flows

### 1. Screenshot Capture

The launcher has three rows separated by dividers. The first row has four screenshot buttons (Area, Full, Window, Pick). The second row has four video buttons. The third row has Settings and Quit buttons. The menu bar popover uses a darker background (`Color.black.opacity(0.25)`) for better contrast.

**Fullscreen capture:**
1. User clicks "Fullscreen" tile in launcher.
2. A 200ms delay allows the launcher window to hide.
3. `ScreenCaptureService.captureFullscreen()` captures the entire main display via ScreenCaptureKit.
4. A `ScreenshotProject` is created with the resulting `CGImage`.
5. The annotation canvas window opens (960x680 default, resizable).

**Area capture:**
1. User clicks "Area" tile.
2. A fullscreen `NSPanel` (borderless, `.screenSaver` level) appears as a dark scrim overlay.
3. The scrim is black at 45% opacity. A crosshair cursor is shown.
4. A hint label at the bottom reads "Drag to select . Esc to cancel".
5. User drags to define a rectangular region. A clear cutout appears showing the selected area, with an accent-colored border.
6. While dragging, hint changes to "Release to capture". A dimension label (monospaced caption in a glass capsule) appears below the selection showing "WxH".
7. On release, if the selection meets the 32x32 minimum, capture fires immediately -- no confirmation button needed.
8. Esc cancels at any time.

**Window capture:**
1. User clicks "Window" tile.
2. A window picker grid opens (640x480 default).
3. Thumbnails are fetched from `ScreenCaptureService.fetchOpenWindows()`.
4. System processes are filtered out: Dock, WindowManager, SystemUIServer, ControlCenter, NotificationCenter, Spotlight, LoginWindow, Finder. Only `windowLayer == 0` windows are shown.
5. User clicks a window thumbnail to capture it.

**File pick:**
1. User clicks "Pick" tile.
2. `NSOpenPanel` opens, filtered to PNG, JPEG, HEIC, TIFF, BMP.
3. Single selection only. Panel message: "Choose an image to annotate".
4. Selected file is loaded as `NSImage` then converted to `CGImage`.
5. Annotation canvas opens with the imported image.

### 2. Annotation Canvas

See the dedicated sections below for tool details, text tool, blur tool, and canvas behavior.

The annotation canvas is the core editing experience. After any capture or file import, a resizable window (960x680 default) opens with:
- A full-width toolbar at the top (`.background(.bar)`)
- The zoomable canvas in the center
- A status bar at the bottom

The user draws annotations using the seven tools, then exports when satisfied.

### 3. Export Flow (Screenshots)

1. User clicks the "Export" button (or presses Cmd+E).
2. A sheet appears with two settings:
   - **Format:** JPEG (default) or PNG, presented as a segmented glass picker.
   - **Scale:** 1x (default), 2x, or 3x, presented as a segmented glass picker.
3. No filename field is shown in this sheet -- filename editing happens in the system save panel.
4. User clicks "Export" (or presses Enter). The sheet dismisses first.
5. After a 400ms delay (to let the sheet dismissal animation complete), `NSSavePanel.runModal()` opens from the parent view. This delay avoids sheet-panel window hierarchy conflicts.
6. Save panel defaults:
   - Directory: `~/Downloads`
   - Filename: `screenshot-YYYY-MM-DD.jpg` (or `.png`)
   - `canCreateDirectories = true`
7. JPEG exports use 0.9 compression factor.
8. On save success, Finder reveals the exported file via `NSWorkspace.shared.selectFile`.

**Export image generation:**
- The export computes a dynamic bounding box: the union of the original image rect and all annotation bounds (with padding for stroke width and arrowheads).
- Output size equals the bounding box -- empty space outside annotations is trimmed, but overflow annotations beyond the image edges are included.
- The image is rendered at its correct offset within the larger canvas.
- Areas where annotations overflow beyond the original image have transparent alpha.
- Rendering uses `CGContext` with `NSBitmapImageRep` (not `NSImage.lockFocus`).
- The CG context is flipped to top-left origin to match image-space coordinates.

### 4. Video Recording

The launcher's second row has four video buttons: Area, Full, Window, and Pick.

**Recording settings (user-configurable in Settings > Video):**
- **Frame rate:** 30 fps (default) or 60 fps.
- **Codec:** H.264 (default) or HEVC (H.265).
- **Show cursor:** On (default) or off.
- **Color space:** sRGB (`CGColorSpace.sRGB`) for accurate, non-washed-out colors.
- All app windows (launcher, HUD, selection overlay, etc.) are automatically excluded from recordings via `SCContentFilter(display:excludingApplications:exceptingWindows:[])`.

**Fullscreen recording:**
1. User clicks "Fullscreen" tile under Video.
2. Recording starts via `VideoRecordingService.startFullscreenRecording()` using ScreenCaptureKit's `SCStream` + `SCRecordingOutput`.
3. A floating HUD appears (280x48, `NSPanel`, borderless, floating, non-activating).
4. The HUD is centered horizontally, 64px from the top of the screen, and is draggable.
5. HUD contents: red pulsing dot, timer (SF Mono), pause/resume button, red stop button. All on a glass material background with 12px corner radius.
6. Timer increments via async Task. When paused, the red dot turns secondary color at 50% opacity and the pulse animation stops.
7. Pause/resume button uses symbol effect `.replace` for smooth icon transitions.
8. Clicking stop ends the recording. The HUD hides, and the video editor window opens.

**Area recording:**
1. Same area selection overlay as screenshots.
2. On release, the overlay is hidden first (`orderOut`), then a 150ms delay ensures it disappears from the display compositor before recording begins.
3. The selected rect (in SwiftUI local points) is converted to native pixel coordinates via `display.width / display.frame.width` scale factor.
4. Output dimensions are forced to even numbers (required by video encoders).
5. `SCStreamConfiguration.sourceRect` is set to capture only the selected region.

**Window recording:**
1. Same window picker as screenshots.
2. Selected window is recorded.

**Video file pick:**
1. `NSOpenPanel` opens, filtered to MOV, MP4, QuickTime.
2. Message: "Choose a video to edit".
3. Video editor opens with the selected file.

### 5. Video Timeline Editing

The video editor window (1080x760 default, resizable) has a VSplitView layout:

**Top section (min 400px, canvas targets 75% of window height):**
- Annotation toolbar: same as screenshot canvas (Select, Arrow, Line, Rectangle, Ellipse, Text) plus a **Crop** toggle button (icon: `crop`). Blur tool is disabled in the video editor. Default tool: Arrow.
- Video preview: `AVPlayerView` wrapped in `NSViewRepresentable`, aspect ratio from video track, grey background (`NSColor.underPageBackgroundColor`).
- The annotation canvas overlay is always visible for drawing. The crop overlay renders on top when crop is toggled on (see Crop Tool below).
- Transport controls below the preview:
  - Skip-to-start, play/pause (symbol effect replace), skip-to-end -- grouped in a glass container.
  - Timecode display (monospaced caption): `M:SS.CC / M:SS.CC` (centisecond precision).
  - Volume slider with speaker icon on the right.

**Bottom section (min 120px):**
- Single ScrollView containing all timeline content (shared scrollbar).
- 3-column layout: `[80px label] [flex timeline] [80px spacer]`
- Video timeline row: label + thumbnail strip (16 thumbnails at 120x68px) with trim handles and playhead.
- Time ruler aligned with the center column, showing `M:SS.CC` format at major ticks.
- 4px gap between time ruler and annotation list.
- Annotation timeline rows: one row per annotation, aligned to the same 3-column grid.

**Annotation timeline rows:**
- Row height: 20px, row pitch: 20px. ZStack-based layout with `.topLeading` alignment.
- Each row: `[80px grip+icon] [flex time bar] [80px delete]`.
- Grip handle (3 horizontal lines icon) on the left for drag-to-reorder.
- Type icon colored with the annotation's color.
- Time bar shows the annotation's time range as a filled accent-colored bar.
- Time bar supports drag to move (whole bar), drag left/right edges to resize timing.
- Delete button (xmark.circle.fill) on the right.
- Selected annotation row uses higher opacity bar (0.7 vs 0.4).
- Display order: reversed from array -- top of list = last in array = frontmost on canvas (highest z-index).
- New annotations appear at the top of the list (appended to end of array).

**Drag-to-reorder (annotation z-index):**
- Zero array mutations during drag -- only visual offsets change.
- ForEach keyed on annotation UUID for stable SwiftUI view identity.
- Proposed drop position computed from absolute drag offset: `round(translation / rowPitch)`.
- Non-dragged rows shift with spring animation (`response: 0.3, dampingFraction: 0.7`) to make room.
- Array is mutated once on drop (single `remove` + `insert`).
- Dragged row: scale 1.05x, drop shadow, 0.9 opacity, z-index 10. Non-dragged: z-index 0.

**Crop tool (persistent toggle):**
- Crop is a **toggle button** independent of annotation tool selection (`isCropActive` + `isCropEditing` state).
- Crop rect uses normalized 0-1 coordinates relative to the video content area (not the player view bounds). Default: full video (0, 0, 1, 1).
- The crop overlay maps coordinates to the actual video content frame within the player (computed via aspect-ratio fitting), so it never extends into letterbox/pillarbox bars.
- Three display modes:
  - **Editing** (`isCropActive && isCropEditing`): dark scrim outside crop area + white border + rule-of-thirds grid + 8 handles (4 corner circles + 4 edge bars) + dimension label. Supports move, corner resize, and edge resize. Minimum crop size: 5%.
  - **Preview** (`isCropActive && !isCropEditing`): dark scrim + white border + dimension label. No handles, no gestures. Annotations are fully interactive. Triggered when user selects an annotation tool while crop is toggled on.
  - **Indicator** (`!isCropActive && crop applied`): dashed white border at 60% opacity + dimension label. No scrim. Non-interactive.
- A "Clear Crop" button appears in the window toolbar when crop is toggled on.
- Annotations are always visible regardless of crop mode (rendered underneath the crop overlay).
- Crop is applied during export (see Export section).

**Text overlays:**
- Each overlay has: text content, start time, duration (default 3s), and position (normalized 0-1 coordinates, default center).
- Overlays are rendered in the export via `CATextLayer` with `AVVideoCompositionCoreAnimationTool`.
- Overlays have fade-in (0.2s) and fade-out (0.2s) animations.
- Font size 32, white, center-aligned, with shadow.

**Playback behavior:**
- Playback automatically stops when reaching the trim end point.
- If play is pressed when at or beyond the trim end, or before the trim start, playback jumps to trim start first.
- `isPlaying` state is driven solely by the periodic time observer (100ms interval), not by toggle actions directly.

### 6. File Opening (Dock Drag, File Pick, URL)

Three pathways for opening files:

**Dock icon drag:**
1. `NSApplicationDelegateAdaptor(AppDelegate.self)` handles `application(_:open:)`.
2. Each URL is forwarded via `NotificationCenter` (`.openFileFromDock`) to the launcher view.
3. The launcher determines file type by extension:
   - Image extensions: png, jpg, jpeg, heic, tiff, bmp, gif, webp
   - Video extensions: mov, mp4, m4v, avi, mkv
4. Images are loaded and opened in a new annotation canvas window.
5. Videos are loaded (asset duration fetched async) and opened in a new video editor window.

**SwiftUI `onOpenURL`:**
- The app entry point handles `onOpenURL` on the launcher window group.
- Same extension-based routing as dock drag.
- Uses `NotificationCenter` to bridge to `openWindow` environment action.

**Info.plist registration:**
- `CFBundleDocumentTypes` declares support for images (public.png, public.jpeg, public.heic, public.tiff, com.microsoft.bmp) and videos (public.movie, public.mpeg-4, com.apple.quicktime-movie).
- `LSHandlerRank: Alternate` -- the app does not claim to be the default handler for any type.
- `CFBundleTypeRole: Viewer`.

Multiple editor windows can coexist simultaneously.

---

## Annotation Tools

The default tool is **Arrow** (both image annotation and video editor).

### Select Tool

- **Icon:** `cursorarrow`
- **Interaction:** Click an annotation to select it (hit testing in reverse draw order -- topmost first). Click empty area to deselect.
- **Hit testing:** Uses a hit padding of `12 + strokeWidth/2` pixels around each annotation. For rectangles/blur, tests against the inset rect. For ellipses, tests against the ellipse equation. For lines/arrows, tests perpendicular distance to the line segment. For text, tests against the estimated text bounding box.
- **Moving:** Drag a selected annotation to reposition it. An undo snapshot is taken before the move starts.
- **Cursor:** Open hand when hovering an annotation, closed hand when dragging/moving, arrow otherwise.
- **Selection highlight:** Dashed blue border (`Color.accentColor`, dash pattern [4,4]) covering the entire annotation including stroke width padding. Selected annotations show full opacity; hovered (non-selected) annotations show 60% opacity.
- **Resize handles:** Blue dot control points (8px diameter) appear on selected annotations. White fill with blue stroke by default; blue fill with white stroke when active. See Resize System section for details.
- **Double-click:** On a text annotation, enters edit mode for that annotation (time-based detection, < 400ms between clicks on same annotation).
- **Delete:** Press Delete or Backspace to remove the selected annotation.

### Arrow Tool

- **Icon:** `arrow.up.right`
- **Interaction:** Drag from start to end. A line is drawn with a filled triangular arrowhead at the end point.
- **Arrowhead:** Filled triangle (not two lines). Head angle is pi/7 (flatter than default). Head size is proportional to line width: `strokeWidth * 5` (multiplied by zoom scale). The line is shortened to meet the base of the triangle head to prevent overlap.
- **Shadow:** Drop shadow applies only to the line portion. The filled arrowhead is drawn without shadow to avoid internal shadow artifacts.
- **Shift modifier:** Snaps the angle to the nearest 45-degree increment.
- **Visual:** Rendered with the selected color and stroke width. Round line caps on the line. Drop shadow (black 45% opacity, radius 3, offset 1,1 -- all scaled by zoom).
- **In-progress:** 50% opacity preview while dragging.
- **Minimum size:** Must exceed 4px in either axis to commit; otherwise discarded.

### Line Tool

- **Icon:** `line.diagonal`
- **Interaction:** Drag from start to end. A straight line with round caps.
- **Shift modifier:** Snaps to nearest 45-degree angle.
- **Visual:** Same shadow and opacity behavior as arrow.

### Rectangle Tool

- **Icon:** `rectangle`
- **Interaction:** Drag to define opposite corners. Renders as a stroked rectangle (border only, no fill).
- **Shift modifier:** Constrains to a perfect square. The larger dimension is used, with sign preserved.
- **Visual:** Same shadow behavior.

### Ellipse Tool

- **Icon:** `circle`
- **Interaction:** Drag to define the bounding box. Renders as a stroked ellipse (border only, no fill).
- **Shift modifier:** Constrains to a perfect circle.
- **Visual:** Same shadow behavior.

### Blur / Mosaic Tool

- **Icon:** `eye.slash`
- **Interaction:** Drag to define a rectangular region. On release, the region is replaced with a mosaic (pixelated) effect.
- **Shift modifier:** Constrains to a perfect square.
- **Visual:** No border or shadow on the mosaic. It appears as solid colored blocks.
- **Z-order:** Blur annotations render under all other annotations (drawn first in the rendering pass, regardless of creation order).
- **In-progress preview:** Semi-transparent gray overlay (35% opacity) with a dashed secondary border -- no pixel sampling during drag for performance.
- **See dedicated Blur/Mosaic section below for implementation details.**

### Text Tool

- **Icon:** `textformat`
- **Interaction:** Click to place a text input field at the click location.
- **Cursor:** I-beam cursor.
- **Double-click on existing text:** Enters edit mode for that text annotation.
- **See dedicated Text Tool section below for full details.**

---

## Selection & Resize System

### Selection Highlight

- All annotation types show a **dashed border** when selected (dash pattern [4, 4], `Color.accentColor`).
- The border covers the entire annotation including stroke width: padded by `strokeWidth * scale / 2 + 2` pixels.
- Hovered (non-selected) annotations show the same dashed outline at 60% opacity.
- Hover cursor: open hand. Drag/move cursor: closed hand.

### Resize Handles

Blue dot control points appear on selected annotations:

- **Arrow / Line:** 2 endpoint handles (`startPoint`, `endPoint`). Cursor: crosshair.
- **Rectangle / Ellipse / Blur:** 8 handles (4 corners + 4 midpoints). Cursors match handle direction:
  - `topCenter`, `bottomCenter`: resizeUpDown
  - `middleLeft`, `middleRight`: resizeLeftRight
  - Corner handles: crosshair
- **Text:** Uses its own resize overlay (see Text Tool Details), no canvas-level handles.

### Handle Appearance

- Default: white fill, blue (`accentColor`) stroke, 8px diameter, 1.5px stroke.
- Hovered: blue at 15% opacity fill, blue stroke.
- Active (being dragged): blue fill, white stroke.

### Resize Behavior

- Dragging a handle updates the annotation's `startPoint`/`endPoint` in image-space.
- For rect/ellipse/blur, handles manipulate the bounding box edges with an 8px minimum dimension.
- An undo snapshot is taken before resize begins.
- Blur annotations trigger mosaic cache rebuild after resize.

---

## Text Tool Details

### Creating New Text

1. With the Text tool selected, click anywhere on the canvas.
2. A text input field appears at the click location with:
   - Transparent background.
   - Left and right blue accent-colored border lines (1.5px wide).
   - Auto-focus on appear (via `@FocusState` with async dispatch).
3. The input field uses `TextEditor` (multi-line capable) with the selected color and font size.
4. Default text box width: 200 image-space pixels.
5. Each click creates a new editing session with a unique `.id()` to ensure fresh `@FocusState`.

### Editing Existing Text

- **From Select tool:** Double-click a text annotation to enter edit mode. Detected via time-based double-click (< 400ms between clicks on the same annotation ID).
- **From Text tool:** Double-click on an existing text annotation to edit it.
- When editing an existing annotation, the input field is pre-populated with the current text, width, and position. Multi-line text is preserved.
- The original annotation is hidden while editing (the input overlay replaces it).

### Text Input Controls

- **Enter:** Inserts a newline (multi-line text supported natively).
- **Escape:** Commits the text. If editing an existing annotation, updates it. If creating new, appends it to annotations. Empty text on an existing annotation deletes it.
- **Click outside:** Commits the text (same behavior as Escape).

### Resize Handles

The text input overlay has four blue dot handles:

- **Left handle:** Horizontal drag adjusts text box width (decreasing). Anchors on the right edge. Minimum width: 60px. Cursor: `resizeLeftRight`.
- **Right handle:** Horizontal drag adjusts text box width (increasing). Minimum width: 60px. Cursor: `resizeLeftRight`.
- **Bottom-right handle:** Diagonal drag for proportional resize. Adjusts both `strokeWidth` (which controls font size) and `textWidth` simultaneously based on a ratio computed from the average of horizontal and vertical drag distance. Stroke range: 1--48. Width minimum: 60px.
- **Bottom-left handle:** Same proportional resize behavior, but anchored on the top-right corner (dragging left increases size, inverted horizontal axis).

### Font Sizing

- Font size formula: `max(28, strokeWidth * 4)`.
- On canvas, the font size is further multiplied by the zoom scale.
- The font is system font, semibold weight.
- Text wraps within the specified `textWidth`.

### Text in Export

- Exported using `NSAttributedString.draw(in:)` with `NSFont.systemFont(ofSize:weight:.semibold)`.
- The draw rect width equals `textWidth`; height is set to 10000 to allow unlimited vertical growth.
- Same font size formula: `max(28, strokeWidth * 4)`.
- Drop shadow is applied via CG context shadow (offset 1,1, blur 3, black 40% opacity).

---

## Blur / Mosaic Tool

### How It Works

1. User drags to define a rectangular region with the Blur tool.
2. During the drag, a lightweight preview is shown: gray overlay at 35% opacity with a dashed border. No pixel sampling occurs during drag for performance.
3. On release (if region exceeds 4px in either axis), the source image pixels within that region are sampled and a mosaic is generated.

### Z-Order

Blur annotations always render under all other annotation types. In the rendering pass, all blur annotations are drawn first (in their array order), followed by all non-blur annotations. This ensures shapes, arrows, lines, and text always appear on top of blurred regions.

### Pixel Sampling Approach

1. The source image (`CGImage`) is cropped to the annotation's image-space rectangle.
2. The block size is `max(8, strokeWidth * 2)` pixels.
3. The number of columns and rows is computed: `ceil(regionWidth / blockSize)` and `ceil(regionHeight / blockSize)`.
4. A small `CGContext` is created at exactly `cols x rows` pixels.
5. The cropped image is drawn into this tiny context with `.medium` interpolation quality. This effectively averages each block's pixels into a single color.
6. The raw pixel data is read directly from the context's data pointer (RGBA, 8 bits per component).
7. Each pixel becomes one block in the mosaic, stored as an `(r, g, b)` tuple (0.0--1.0).

### Alpha Handling

- The sampling context uses `CGImageAlphaInfo.noneSkipLast` -- fully opaque, no transparency. This ensures the mosaic blocks are solid and cannot "bleed through" to reveal the underlying content.

### Caching Strategy

- Mosaic data is cached per annotation in `mosaicCache: [UUID: CachedMosaic]`.
- `CachedMosaic` stores: the image-space rect, column/row counts, block size, and the flat array of RGB colors.
- Cache is populated once on annotation commit.
- Cache is rebuilt entirely (`rebuildMosaicCache()`) on undo operations or when a blur annotation is moved or resized (since the underlying pixels change).
- Cache entries are removed individually when a blur annotation is deleted.

### Irreversibility Guarantee

- The mosaic is computed from the source image pixels, but the original image is never modified.
- However, the mosaic rendering is opaque and covers the original pixels completely in both canvas display and export.
- Undo removes the blur annotation entirely (restoring the original view), but there is no way to "partially" undo or see through a committed blur.

---

## Undo / Redo

### Mechanism

- Snapshot-based: each mutation pushes the full `[Annotation]` array onto the undo stack before modification.
- **Undo stack:** Up to 50 levels (oldest entries are dropped when the cap is exceeded).
- **Redo stack:** Up to 50 levels. The redo stack is cleared whenever a new mutation occurs (standard undo/redo behavior).

### Undo (Cmd+Z)

- Pops the last snapshot from the undo stack, pushes the current state onto the redo stack, and restores the snapshot.
- Mosaic cache is rebuilt after undo.

### Redo (Cmd+Shift+Z)

- Pops the last snapshot from the redo stack, pushes the current state onto the undo stack, and restores the snapshot.
- Mosaic cache is rebuilt after redo.

### Clear All Annotations

- Triggered by the trash icon button in the toolbar.
- Shows a confirmation dialog ("Clear All Annotations" / "This will remove all annotations. This action can be undone.") with Cancel and "Clear All" (destructive) buttons.
- On confirm: pushes undo snapshot, clears all annotations and mosaic cache, deselects.
- The action is undoable via Cmd+Z.

---

## Stroke Width

- **Range:** 4px to 12px.
- **Default:** 6px.
- Displayed in the toolbar as a filled circle (size clamped for display) plus monospaced width number.
- Picker shows available options in a grid layout with active selection highlighted with `accentColor` at 20% opacity background.

---

## Export

### Screenshot Export Settings

| Setting | Options | Default |
|---------|---------|---------|
| Format  | JPEG, PNG | JPEG |
| Scale   | 1x, 2x, 3x | 1x |

### Video Export Settings

| Setting  | Options | Default |
|----------|---------|---------|
| Format   | MP4, MOV | MP4 (from Settings) |
| Quality  | Low (640x480), Medium (1280x720), High (1920x1080), Max (highest) | Medium (from Settings) |
| Filename | Editable text field | `recording-YYYY-MM-DD_HH-mm-ss` |

### Screenshot Export Details

- **File picker:** `NSSavePanel` with `canCreateDirectories = true`. Defaults to `~/Downloads`.
- **Suggested filename:** `screenshot-YYYY-MM-DD_HH-mm-ss.{ext}`
- **JPEG compression:** 0.9 factor.
- **Post-export:** Finder reveals the file.

### Dynamic Bounds

The exported image is not simply the original image dimensions. The export engine computes a bounding box that is the union of:
- The original image rect (origin 0,0 to imageSize).
- Every annotation's bounds, padded by stroke width + 10px (arrowheads get additional `max(12, strokeWidth*4)` padding).

This means:
- Annotations that extend beyond the image edges are fully included.
- If all annotations are within the image, the output matches the image size.
- Empty space beyond the image but within annotation bounds gets transparent alpha.

### Coordinate System

- The CG context is flipped to top-left origin (`translateBy(x:0, y:height)` + `scaleBy(x:1, y:-1)`).
- The source image requires an additional un-flip for correct rendering (CGImage.draw uses bottom-left origin).
- `NSGraphicsContext` is created from the CGContext with `flipped: true` for text drawing compatibility.

### Video Export Details

- Uses `AVMutableComposition` to apply trim range.
- Audio track is included if present.
- **Crop:** If a crop rect is set (and not full-frame), the video composition's render size is adjusted to the cropped pixel dimensions (forced to even numbers). The track's `preferredTransform` is composed with a crop translation to preserve rotation. The export forces `AVAssetExportPresetHighestQuality` when crop is active (fixed-resolution presets ignore custom `renderSize`). The exported video contains only the cropped area.
- **Annotations:** Rendered as CALayers via `AVVideoCompositionCoreAnimationTool`:
  - Annotation coordinates are stored in original video space (pixels). When a crop is active, annotation `startPoint`/`endPoint` are offset by the crop origin (`crop.minX * origWidth`, `crop.minY * origHeight`) to map into the cropped coordinate space.
  - The original video size (with `preferredTransform` applied) is loaded from the source track and passed to the composition builder for accurate coordinate mapping.
  - Arrow: CAShapeLayer for shaft + filled triangle head, with shadow.
  - Line: CAShapeLayer with round caps, with shadow.
  - Rectangle/Ellipse: CAShapeLayer (stroke only), with shadow.
  - Blur: CALayer with gray fill (0.5 gray, 60% opacity).
  - Text: CATextLayer with system font, semibold, with shadow.
  - All Y coordinates are flipped from top-left (SwiftUI) to bottom-left (Core Animation).
  - Time-based visibility: CAKeyframeAnimation on opacity with keyframes at annotation start/end times.
- **Text overlays:** Rendered via `CATextLayer` with fade-in/out animations.
- Export uses `AVAssetExportSession` with the selected quality preset.
- Post-export: Finder reveals the file.

---

## Canvas Behavior

### Zoom

- **Initial zoom:** Fit-to-window with 48px padding on all sides, capped at 1.0 (never zooms in beyond actual size on open).
- **Formula:** `min((viewportWidth - 48) / imageWidth, (viewportHeight - 48) / imageHeight, 1.0)`.
- **Pinch-to-zoom:** `MagnifyGesture`, range 0.1x to 8.0x.
- **Zoom buttons:** Minus (-0.25) and plus (+0.25) steps in the status bar.
- **Fit button:** Returns to fit-to-window calculation.
- **1:1 button:** Sets zoom to exactly 1.0.
- **Zoom display:** Monospaced percentage in the status bar (e.g., "67%").

### Canvas Layout

- The canvas always fills the viewport -- it is never smaller than the window's geometry reader size.
- When the image (at current zoom) is smaller than the viewport, the image is centered.
- When the image is larger, scroll bars appear (horizontal + vertical `ScrollView`).
- Canvas size: `max(viewportWidth, imageWidth * zoom)` by `max(viewportHeight, imageHeight * zoom)`.
- Image offset within canvas: `(canvasWidth - imageWidth*zoom) / 2` in each axis.

### Background

- Canvas background: `Color(.underPageBackgroundColor)`.
- Behind the image: 8px checkerboard pattern (alternating `controlBackgroundColor` and `separatorColor` at 30% opacity) to indicate transparency.

### Overflow Drawing

- Annotations can be drawn beyond the image edges. The SwiftUI Canvas overlay covers the entire scrollable content area.
- Overflow annotations are visible on canvas and included in exports.

### WYSIWYG

- Stroke widths, font sizes, arrowhead sizes, and shadow radii are all multiplied by the zoom scale factor (`imageFrame.width / imageSize.width`).
- This ensures what you see at any zoom level matches exactly what the export produces at 1x.

### Video Editor Canvas

- The video editor annotation canvas uses `videoContentFrame(in: containerSize)` to compute the actual video content rect within the player view (aspect-ratio fitted). This `imageFrame` is used for all coordinate mapping (`toImagePoint`/`toViewPoint`), ensuring annotations align with the video content area — not the full player container including letterbox/pillarbox bars.
- When the editor canvas is resized, annotations scale proportionally because they are stored in image-space (video pixel) coordinates and remapped on each frame via the updated `imageFrame`.

---

## Keyboard Shortcuts

### Annotation Canvas

| Shortcut | Action |
|----------|--------|
| Cmd+Z | Undo |
| Cmd+Shift+Z | Redo |
| Cmd+E | Export (opens export settings sheet) |
| Delete | Remove selected annotation |
| Backspace | Remove selected annotation |
| Shift+Drag | Constrain shape (square, circle, or 45-degree snap) |
| Enter (while editing text) | Insert new line |
| Escape (while editing text) | Commit text |
| Click outside (while editing text) | Commit text |

### Video Editor

| Shortcut | Action |
|----------|--------|
| Cmd+E | Export video |
| Space | Toggle play/pause |
| J | Seek backward 5 seconds (clamped to trim start) |
| K | Pause (if playing) |
| L | Seek forward 5 seconds (clamped to trim end) |
| Delete | Remove selected annotation |
| Backspace | Remove selected annotation |

All video editor keyboard shortcuts (Space, J, K, L, Delete, Backspace) are placed on the focusable annotation canvas overlay. When text editing is active (`isEditingText`), all shortcuts return `.ignored` so key events pass through to the TextEditor. The `.focusable()` canvas loses focus when TextInputOverlay's TextEditor gains focus.

### Launcher

| Shortcut | Action |
|----------|--------|
| Escape | Quit application |

---

## Design System

### Liquid Glass Patterns

- **Tool buttons:** Wrapped in `GlassEffectContainer` groups. Unselected: `.glassEffect(.regular.interactive())`. Selected: `.glassEffect(.clear.interactive())` with a blue `Circle` fill background and white icon.
- **Morphing animation:** `glassEffectID` is used to create smooth morphing transitions when switching between selected/unselected states. The active tool gets ID `"activeTool"`, inactive tools get `"tool-{icon}"`.
- **Segmented pickers** (format, scale, quality): Same blue-capsule-background + white-text pattern for the active item, with `glassEffectID` morphing.
- **Action buttons:** `.buttonStyle(.glassProminent)` for primary actions (Export), `.buttonStyle(.glass)` for secondary (Cancel).
- **Toolbar/status bar backgrounds:** `.background(.bar)`.
- **Recording HUD:** `.glassEffect(.regular, in: .rect(cornerRadius: 12))`.
- **Area selection hints/dimensions:** `.glassEffect(.regular, in: .capsule)`.

### Active Button Style

Selected/active states consistently use:
- `Color.accentColor` (blue) filled shape background (Circle for tools, Capsule for pickers).
- White foreground (icon or text).
- `.glassEffect(.clear.interactive())` to make the glass effect transparent and let the blue background show through.

### Toolbar Layout

The annotation toolbar includes (left to right):
- Tool group: Select, Arrow, Line, Rectangle, Ellipse, Blur, Text, and optionally Crop (video editor only)
- Color picker button (opens popover)
- Stroke width button (opens popover)
- Undo button (Cmd+Z)
- Redo button (Cmd+Shift+Z)
- Trash button (clear all, with confirmation dialog)
- Export button (Cmd+E)

### Color Palette

The annotation color picker offers 10 preset colors:
1. Red (default)
2. Orange
3. Yellow
4. Green
5. Blue
6. Purple
7. Pink
8. Cyan
9. White
10. Black

Plus a custom `ColorPicker` (no opacity support) below a divider.

Colors are displayed as filled circles (28px) in a 5-column grid with a subtle stroke border (`primary` at 15% opacity).

### Semantic Color Tokens

| Token | Usage |
|-------|-------|
| `Color(.windowBackgroundColor)` | Window backgrounds |
| `Color(.controlBackgroundColor)` | Panels, sidebars, checkerboard light squares |
| `Color(.underPageBackgroundColor)` | Canvas background |
| `Color(.labelColor)` | Primary text |
| `Color(.secondaryLabelColor)` | Captions, hints, timecodes |
| `Color.accentColor` | Selected states, primary actions, selection borders |
| `Color.red` | Recording indicator, stop button, default annotation color |

### Typography

- System font (SF Pro) throughout.
- Monospaced design variant (`.design(.monospaced)`) for: dimensions, timecodes, zoom percentage, stroke width labels.
- Annotation text: system font, semibold weight, size `max(28, strokeWidth * 4)`.
- Launcher tile buttons: icon size 20, label size 10, 52px height, glass tile style with 10px corner radius.
- Export dialog titles: size 20, semibold.
- Export dialog section labels: size 13, semibold.

### Spacing

4px base grid: 4, 8, 12, 16, 24, 32, 48, 64.

---

## Settings

The app settings window (450x340, tabbed) has three tabs:

### General Tab
- **Appearance:** Theme picker (System / Light / Dark), segmented picker. Default: System. Applied via `NSApp.appearance` -- `nil` for system, `.aqua` for light, `.darkAqua` for dark. Changes take effect immediately on all windows.
- **Display mode:** Multi-toggle for Dock and Menu Bar visibility. At least one must remain active (last active toggle is disabled). Dock toggles `NSApp.activationPolicy` (`.regular` / `.accessory`). Menu Bar toggles the status bar item visibility.
- **Global shortcut:** Custom key recorder for "Activate Screenwright" hotkey. Default: Cmd+Shift+S. Requires at least one modifier key. Escape cancels recording.

### Image Tab
- **Default format:** JPEG (default) or PNG, segmented picker.
- **JPEG quality:** Slider 10%--100%, default 85%. Only visible when JPEG is selected.
- mozjpeg encoder indicator (green dot).

### Video Tab
- **Recording section:**
  - Frame rate: 30 fps (default) or 60 fps, segmented picker.
  - Codec: HEVC (H.265) or H.264 (default), segmented picker.
  - Show cursor toggle (default: on).
- **Export defaults section:**
  - Default format: MP4 (default) or MOV, segmented picker.
  - Default quality: Low / Medium (default) / High / Max, segmented picker.

All settings are persisted via `@AppStorage` (UserDefaults).

---

## Performance

### GPU Acceleration
- Annotation canvas rendering uses `.drawingGroup()` on the SwiftUI `Canvas`, which enables Metal-backed offscreen rendering. This moves all annotation drawing to the GPU for smoother performance with many annotations.

---

## Sandbox & Entitlements

| Entitlement / Setting | Value | Reason |
|------------------------|-------|--------|
| `ENABLE_APP_SANDBOX` | `YES` | App runs sandboxed for security. |
| `ENABLE_USER_SELECTED_FILES` | `readwrite` | Required for `NSSavePanel` export and `NSOpenPanel` file import. |
| `NSScreenCaptureUsageDescription` | Present in Info.plist | Required for ScreenCaptureKit screen recording permission prompt. |

**Screen recording permission:** `CGRequestScreenCaptureAccess()` is called at app launch (`applicationDidFinishLaunching`) to trigger the system permission prompt. A build phase script resets TCC permissions (`tccutil reset ScreenCapture`) on debug builds so the app re-prompts after each clean build.

---

## Architecture

### State Management

- **`@Observable`** (Observation framework, not `ObservableObject`/Combine) for modern granular reactivity.
- **`AppState`** (`@Observable`): Top-level app state holding dictionaries of `ScreenshotProject` and `VideoProject` by UUID, current `AppMode`, and optional `RecordingState`.
- **`AnnotationViewModel`** (`@Observable`): Per-canvas state including tool selection, color, stroke width, annotations, undo/redo stacks (50-level cap each), mosaic cache, text editing state, hit testing, coordinate mapping, and CG export rendering.
- **`VideoEditorViewModel`** (`@Observable`): Per-editor state including AVPlayer, playback state, thumbnails, current time, and trim/crop management.
- **`VideoAnnotationViewModel`** (`@Observable`): Per-video-editor annotation state with time-based visibility filtering, coordinate mapping to video dimensions, and annotation clamping to video bounds.
- **`@State`** for view-local state (zoom, popovers, sheet presentation).
- **`@Environment(AppState.self)`** for passing app state down the view hierarchy.

### File Structure

```
screenwright/
  screenwrightApp.swift            -- App entry, WindowGroups, AppDelegate, file open
  Info.plist                       -- CFBundleDocumentTypes for dock drag
  Models/
    Annotation.swift               -- AnnotationTool enum (incl. crop), AnnotationType enum, Annotation struct, ResizeHandle enum
    ScreenshotProject.swift        -- CGImage + [Annotation] + capture date
    VideoProject.swift             -- File URL + trim range + [TextOverlay] + [Annotation] + cropRect + capture date
    TextOverlay.swift              -- Text overlay model (text, timing, position)
    CaptureType.swift              -- .image / .video enum
  Services/
    ScreenCaptureService.swift     -- SCScreenshotManager + window enumeration
    VideoRecordingService.swift    -- SCStream + SCRecordingOutput
    ExportService.swift            -- AVAssetExportSession + AVMutableComposition + text overlay rendering
  Views/
    Launcher/
      LauncherView.swift           -- Main launcher + file open notification handling
      GridTile.swift               -- Reusable glass tile button
    Capture/
      AreaSelectionView.swift      -- Drag-to-select overlay content
      WindowPickerView.swift       -- Window grid picker
    Annotation/
      AnnotationCanvasView.swift   -- Canvas + toolbar + status bar + export dialog + text input overlay
      AnnotationViewModel.swift    -- Drawing logic, hit testing, mosaic, coordinates, resize, undo/redo, CG export
    Recording/
      RecordingHUDView.swift       -- Floating HUD content (timer, pause, stop)
      RecordingHUDController.swift -- NSPanel management + timer
    VideoEditor/
      VideoEditorView.swift        -- Editor layout + transport controls + export dialog + annotation timeline + crop overlay
      VideoAnnotationOverlay.swift -- Video annotation ViewModel (drawing, hit testing, time filtering, clamping)
      VideoPlayerView.swift        -- AVPlayerView NSViewRepresentable wrapper
      TimelineView.swift           -- Thumbnail strip + trim handles + playhead
      TextOverlayListView.swift    -- Text overlay CRUD
      TimeRulerView.swift          -- Time markers
    Settings/
      SettingsView.swift           -- App settings (General, Image, Video tabs)
    Shared/
      GlassExtensions.swift        -- glassCard, glassButton, cursor helpers, GlassTileStyle
  Shared/
    AppState.swift                 -- Observable app state + AppMode enum + RecordingState
  AppKitBridge/
    AreaSelectionWindow.swift      -- NSPanel for area selection overlay
```

### Key Design Decisions

1. **SwiftUI `Canvas`** for annotation rendering -- efficient for drawing geometric shapes, text, and mosaic blocks without creating individual SwiftUI views per annotation.

2. **AppKit `NSPanel`** for area selection and recording HUD -- these need to float above all windows (`.screenSaver` / `.floating` level) without stealing focus from other apps.

3. **`NSBitmapImageRep`** for export rendering instead of `NSImage.lockFocus()` -- more reliable on modern macOS and gives direct control over the CGContext.

4. **`NSSavePanel.runModal()`** called from the parent view after sheet dismissal -- avoids window hierarchy conflicts that occur when presenting a system panel from within a sheet.

5. **Mosaic cache** -- pre-computed block colors stored per annotation avoid expensive CGContext allocation on every frame during canvas rendering.

6. **Window groups with UUID values** -- multiple annotation and video editor windows can coexist. Each window is opened by passing a project UUID, and the window group looks up the project from `AppState`.

7. **NotificationCenter bridge** for file opening -- `NSApplicationDelegate.application(_:open:)` cannot directly access SwiftUI's `@Environment(\.openWindow)`, so notifications bridge the AppKit delegate to the SwiftUI view layer.

8. **Snapshot-based undo/redo** -- `undoStack` and `redoStack` as `[[Annotation]]`. Each mutation pushes the full annotation array before modification. 50-level cap on both stacks. Redo stack is cleared on new mutations.

9. **Coordinate mapping** -- all annotations are stored in image-space coordinates (pixels). The view model provides `toImagePoint` and `toViewPoint` for converting between view coordinates (which depend on zoom and image position) and image coordinates (which are stable).

10. **Zero external packages** -- ScreenCaptureKit, AVFoundation, Core Graphics, and AppKit cover all capture, recording, rendering, and export needs.

11. **Two-pass rendering for z-order** -- blur annotations are drawn in a first pass, all other annotations in a second pass. This ensures blur regions always appear behind shapes, arrows, lines, and text regardless of creation order.

12. **Separated arrow rendering** -- arrows use a custom two-layer draw: line with shadow in one layer, filled triangle head without shadow in another. This prevents the shadow from appearing inside the arrowhead.

13. **Video annotation clamping** -- annotations drawn on video are clamped to video bounds. Drawing/resize operations clamp individual points; move operations use bounding-box offset to keep entire shapes within bounds.

14. **Stable drag-to-reorder** -- annotation timeline reorder uses UUID-keyed ForEach with visual offset during drag (no array mutations). Proposed index computed from absolute position (`round(offset / rowPitch)`), preventing the oscillation bug that occurs with cumulative-offset swap approaches.

15. **`.drawingGroup()` for GPU acceleration** -- annotation Canvas uses Metal-backed offscreen rendering via `.drawingGroup()` for smooth performance with many annotations.
