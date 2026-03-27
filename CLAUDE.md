# Screenwright

Native macOS screenshot & video capture app with Liquid Glass UI. macOS 26+ / Xcode 26.2 / Swift 5.

## Build & Run

```bash
xcodebuild -scheme screenwright -configuration Debug build
```

Open `screenwright.xcodeproj` in Xcode for full build/run/debug.

## Architecture

- **UI:** SwiftUI with `@Observable` (not ObservableObject/Combine)
- **State:** `AppState` (app-wide), `AnnotationViewModel` (per-canvas), `VideoEditorViewModel` (per-editor)
- **AppKit bridge:** `NSPanel` for area selection overlay, recording HUD, recording overlay
- **Capture:** ScreenCaptureKit (`SCStream`, `SCRecordingOutput`, `SCScreenshotManager`)
- **Export:** `CGContext` + `NSBitmapImageRep` for images, `AVAssetExportSession` for video
- **Dependencies:** Zero external -- Apple frameworks only

## Key Conventions

- All app windows are excluded from screen recordings via `SCContentFilter(display:excludingApplications:exceptingWindows:[])`
- Annotations stored in image-space coordinates; view model converts to/from view coords
- Undo/redo is snapshot-based (full `[Annotation]` array), 50-level cap
- Area selection rects are in SwiftUI view coordinates (top-left origin)
- Video encoder requires even pixel dimensions
- Theme (light/dark/system) applied globally via `NSApp.appearance`
- Settings persisted via `@AppStorage` (UserDefaults)
- Launcher UI: 3 rows (image, video, settings+quit) separated by dividers
- Menu bar popover uses darker background for contrast
