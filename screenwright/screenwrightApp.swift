import SwiftUI
import AVFoundation

@main
struct screenwrightApp: App {
    @State private var appState = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup(id: "launcher") {
            LauncherView()
                .permissionOverlay()
                .environment(appState)
                .onOpenURL { url in
                    handleOpenFile(url)
                }
                .onAppear {
                    appDelegate.appState = appState
                    RecordingCoordinator.shared.appState = appState
                    appDelegate.setupMenuBar(appState: appState)
                    // The launcher lives on every Space, so focusing it can never
                    // switch the user to another desktop. No traffic lights — it's
                    // a floating palette, dismissed with Esc, not a document window.
                    DispatchQueue.main.async {
                        NSApp.windows
                            .filter { $0.identifier?.rawValue.contains("launcher") == true }
                            .forEach { window in
                                window.collectionBehavior.insert(.canJoinAllSpaces)
                                for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                                    window.standardWindowButton(button)?.isHidden = true
                                }
                            }
                        // Re-apply now that the window exists — in menu-bar-only
                        // mode this hides the WindowGroup launcher (the popover is
                        // the launcher there).
                        appDelegate.applyDisplayMode()
                    }
                }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 520, height: 360)
        .windowStyle(.hiddenTitleBar)

        WindowGroup(id: "annotation", for: UUID.self) { $projectID in
            if let id = projectID, let project = appState.screenshotProject(id: id) {
                AnnotationCanvasView(project: project)
                    .environment(appState)
            }
        }
        .defaultSize(width: 960, height: 680)
        .restorationBehavior(.disabled)

        WindowGroup(id: "windowPicker", for: CaptureType.self) { $captureType in
            if let type = captureType {
                WindowPickerView(captureType: type)
                    .environment(appState)
            }
        }
        .defaultSize(width: 640, height: 480)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)

        WindowGroup(id: "appPicker", for: CaptureType.self) { $captureType in
            if let type = captureType {
                ApplicationPickerView(captureType: type)
                    .environment(appState)
            }
        }
        .defaultSize(width: 560, height: 420)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)

        WindowGroup(id: "screenPicker", for: CaptureType.self) { $captureType in
            if let type = captureType {
                ScreenPickerView(captureType: type)
                    .environment(appState)
            }
        }
        .defaultSize(width: 540, height: 400)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)

        WindowGroup(id: "videoEditor", for: UUID.self) { $projectID in
            if let id = projectID, let project = appState.videoProject(id: id) {
                VideoEditorView(project: project)
                    .environment(appState)
            }
        }
        .defaultSize(width: 1080, height: 760)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)

        Window("Share to Cloudinary", id: "cloudUpload") {
            CloudUploadView()
        }
        .defaultSize(width: 480, height: 460)

        Window("Shared Files", id: "cloudGallery") {
            CloudGalleryView()
        }
        .defaultSize(width: 640, height: 520)

        Settings {
            SettingsView()
        }
    }

    private func handleOpenFile(_ url: URL) {
        openFile(url, appState: appState)
    }
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    var appState: AppState?
    private var menuBarController: MenuBarController?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var drawGlobalMonitor: Any?
    private var drawLocalMonitor: Any?
    private var isTerminating = false

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let appState else { return }
        for url in urls {
            openFile(url, appState: appState)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Dock icon clicked: if neither the launcher nor an editor is on screen,
    /// bring the launcher back. Checked against those windows specifically —
    /// AppKit's `hasVisibleWindows` counts Settings too, which used to swallow
    /// the click. Returns false when we reuse the existing window, otherwise
    /// SwiftUI's default reopen spawns a duplicate launcher.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard NSApp.windows.contains(where: { $0.identifier?.rawValue.contains("launcher") == true })
        else { return true }
        let launcherVisible = NSApp.windows.contains {
            $0.isVisible && $0.identifier?.rawValue.contains("launcher") == true
        }
        let editorsVisible = NSApp.windows.contains { $0.isVisible && Self.isEditorWindow($0) }
        if !launcherVisible && !editorsVisible {
            MainActor.assumeIsolated { showLauncherWindow() }
            return false
        }
        return true
    }

    /// Only one instance of the app may run — a second launch (`open -n`, a
    /// duplicated bundle copy) hands focus to the existing instance and quits
    /// before any UI appears.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let current = NSRunningApplication.current
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != current.processIdentifier }
        if let other = existing.first {
            other.activate()
            NSApp.terminate(nil)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        CGRequestScreenCaptureAccess()
        #endif
        purgeTempFiles()
        registerGlobalShortcut()
        applyDisplayMode()
        applyTheme()
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged),
            name: UserDefaults.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(editorWindowWillClose),
            name: NSWindow.willCloseNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidResignKey),
            name: NSWindow.didResignKeyNotification, object: nil
        )
    }

    /// `.moveToActiveSpace` is a landing-only flag (`openEditorOnActiveSpace`); if
    /// it outlives the landing, every later focus teleports the window to whichever
    /// display holds the active Space. A window can only be re-focused after it
    /// resigned key, so stripping here guarantees the flag is gone by then.
    @objc private func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window.collectionBehavior.contains(.moveToActiveSpace) else { return }
        window.collectionBehavior.remove(.moveToActiveSpace)
    }

    func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
    }

    /// Re-shows the launcher *window* (never the popover) when the last editor
    /// window closes, so finishing an edit lands the user back at the capture
    /// surface instead of nowhere.
    @objc private func editorWindowWillClose(_ notification: Notification) {
        guard !isTerminating,
              let window = notification.object as? NSWindow,
              Self.isEditorWindow(window) else { return }
        // Defer past the close so the visibility check sees the final window set.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.isTerminating else { return }
            let editorsRemain = NSApp.windows.contains { $0.isVisible && Self.isEditorWindow($0) }
            if !editorsRemain {
                MainActor.assumeIsolated { showLauncherWindow() }
            }
        }
    }

    private static func isEditorWindow(_ window: NSWindow) -> Bool {
        guard let id = window.identifier?.rawValue else { return false }
        return id.contains("annotation") || id.contains("videoEditor")
    }

    /// Removes leftover export/share files from the app's temp directory. These are produced by
    /// drag-export and Cloudinary uploads and are never needed across launches.
    private func purgeTempFiles() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let contents = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else { return }
        for url in contents {
            try? fm.removeItem(at: url)
        }
    }

    func setupMenuBar(appState: AppState) {
        guard menuBarController == nil else { return }
        menuBarController = MenuBarController(appState: appState)
        applyDisplayMode()
    }

    // MARK: - Display mode

    func applyDisplayMode() {
        let defaults = UserDefaults.standard
        let showInDock = defaults.object(forKey: "displayModeDock") as? Bool ?? false
        let showInMenu = defaults.object(forKey: "displayModeMenu") as? Bool ?? true

        // Activation policy: .regular shows dock icon, .accessory hides it
        let policy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if policy == .accessory {
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        // The floating launcher window is a Dock-mode surface; in menu-bar-only
        // mode the popover is the launcher and the window stays hidden.
        if !showInDock {
            NSApp.windows
                .filter { $0.identifier?.rawValue.contains("launcher") == true }
                .forEach { $0.orderOut(nil) }
        }

        // Menu bar visibility
        menuBarController?.setVisible(showInMenu)
    }

    // MARK: - Theme

    func applyTheme() {
        let theme = UserDefaults.standard.string(forKey: "appTheme") ?? "system"
        switch theme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":  NSApp.appearance = NSAppearance(named: .darkAqua)
        default:      NSApp.appearance = nil
        }
    }

    // MARK: - Settings observer

    @objc private func settingsChanged() {
        registerGlobalShortcut()
        applyDisplayMode()
        applyTheme()
    }

    private func registerGlobalShortcut() {
        if let gm = globalMonitor { NSEvent.removeMonitor(gm); globalMonitor = nil }
        if let lm = localMonitor { NSEvent.removeMonitor(lm); localMonitor = nil }
        if let gm = drawGlobalMonitor { NSEvent.removeMonitor(gm); drawGlobalMonitor = nil }
        if let lm = drawLocalMonitor { NSEvent.removeMonitor(lm); drawLocalMonitor = nil }

        let keyCode = UInt16(UserDefaults.standard.integer(forKey: "globalShortcutKeyCode"))
        let modRaw = UserDefaults.standard.integer(forKey: "globalShortcutModifiers")

        // Default: Cmd+Shift+S (keyCode 1) if not configured
        let targetKey = keyCode > 0 ? keyCode : 1
        let targetMods: NSEvent.ModifierFlags = modRaw > 0
            ? NSEvent.ModifierFlags(rawValue: UInt(modRaw)).intersection(.deviceIndependentFlagsMask)
            : [.command, .shift]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == targetKey && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == targetMods {
                self?.activateLauncher()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == targetKey && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == targetMods {
                self?.activateLauncher()
                return nil
            }
            return event
        }

        // Draw-mode toggle shortcut — default ⌘⇧D (keyCode 2)
        let drawKeyStored = UInt16(UserDefaults.standard.integer(forKey: "drawShortcutKeyCode"))
        let drawModRaw = UserDefaults.standard.integer(forKey: "drawShortcutModifiers")
        let drawKey = drawKeyStored > 0 ? drawKeyStored : 2
        let drawMods: NSEvent.ModifierFlags = drawModRaw > 0
            ? NSEvent.ModifierFlags(rawValue: UInt(drawModRaw)).intersection(.deviceIndependentFlagsMask)
            : [.command, .shift]

        drawGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == drawKey && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == drawMods {
                ScreenDrawController.shared.toggle()
            }
        }
        drawLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == drawKey && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == drawMods {
                ScreenDrawController.shared.toggle()
                return nil
            }
            return event
        }
    }

    private func activateLauncher() {
        NSApp.activate(ignoringOtherApps: true)

        // Menu-bar-first: in accessory mode the popover is the canonical launcher.
        // It's anchored to the status item, so it always appears on the current
        // Space — no floating window to strand on another desktop.
        let showInDock = UserDefaults.standard.object(forKey: "displayModeDock") as? Bool ?? false
        let showInMenu = UserDefaults.standard.object(forKey: "displayModeMenu") as? Bool ?? true
        if !showInDock && showInMenu, menuBarController?.showPopover() == true {
            return
        }

        // Dock mode (or menu bar hidden): use the floating window. It joins all
        // Spaces, so it appears on the current desktop instead of switching to one.
        if let launcher = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("launcher") == true }) {
            launcher.collectionBehavior.insert(.canJoinAllSpaces)
            launcher.makeKeyAndOrderFront(nil)
        } else {
            NotificationCenter.default.post(name: .showLauncher, object: nil)
        }
    }
}

// MARK: - Menu Bar Controller

final class MenuBarController: NSObject {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover
    private var appState: AppState

    init(appState: AppState) {
        self.appState = appState
        popover = NSPopover()
        super.init()

        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: LauncherView(topInset: 32)
                .permissionOverlay()
                .environment(appState)
                .background(.regularMaterial)
        )

        createStatusItem()

        NotificationCenter.default.addObserver(
            self, selector: #selector(dismissPopover),
            name: .dismissMenuBarPopover, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(recordingPhaseChanged),
            name: .recordingPhaseChanged, object: nil
        )
    }

    private func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.button?.target = self
        statusItem?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusItem()
    }

    /// Right-click on the status item pops a Quit menu — the accessory-app stand-in
    /// for a Force Quit entry, reachable even when the popover is blocked by the
    /// permission overlay or a recording is in flight. Returns true when handled.
    private func showQuitMenuIfRightClick() -> Bool {
        guard NSApp.currentEvent?.type == .rightMouseUp, let item = statusItem else { return false }
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit Screenwright", action: #selector(quit), keyEquivalent: "q").target = self
        // Assigning a menu makes the next click track it; clear it after so
        // left-clicks go back to the phase action.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
        return true
    }

    @objc private func quit() { quitScreenwright() }

    /// Keeps the menu-bar item in sync with the HUD: idle → Start (armed) →
    /// countdown → Stop (recording), and back to idle when the session clears.
    /// Driven by explicit `.recordingPhaseChanged` posts from the coordinator —
    /// the old `withObservationTracking` re-arm chain could miss the final
    /// transition and leave a stuck Stop button after a recording ended.
    @objc private func recordingPhaseChanged() {
        updateStatusItem()
    }

    /// Reflects the current recording phase on the status-item button. Keys off the
    /// phase (never `isRecording`, which is always true) so the button reverts to the
    /// plain app icon the moment `recordingState` becomes nil.
    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }

        switch appState.recordingState?.phase {
        case nil:
            let icon = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: "Screenwright")
            icon?.isTemplate = true
            button.image = icon
            button.title = ""
            button.contentTintColor = nil
            button.action = #selector(togglePopover)

        case .armed:
            let icon = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Start recording")
            icon?.isTemplate = true
            button.image = icon
            button.title = ""
            button.contentTintColor = .systemRed
            button.action = #selector(startRecording)

        case .countdown(let n):
            button.image = nil
            button.title = "\(n)"
            button.contentTintColor = .systemRed
            button.action = #selector(stopRecording)

        case .recording, .paused:
            let icon = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
            icon?.isTemplate = true
            button.image = icon
            button.title = ""
            button.contentTintColor = .systemRed
            button.action = #selector(stopRecording)
        }
    }

    func setVisible(_ visible: Bool) {
        if visible && statusItem == nil {
            createStatusItem()
        } else if !visible, let item = statusItem {
            popover.performClose(nil)
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // Status-item actions run on the main thread, so it's safe to hop onto the
    // coordinator's main-actor isolation synchronously.
    @objc private func startRecording() {
        if showQuitMenuIfRightClick() { return }
        MainActor.assumeIsolated { RecordingCoordinator.shared.start() }
    }

    @objc private func stopRecording() {
        if showQuitMenuIfRightClick() { return }
        MainActor.assumeIsolated { RecordingCoordinator.shared.stop() }
    }

    /// The popover never adopts the hosting controller's size on its own — a fixed
    /// `contentSize` clipped the launcher's bottom (Tools) row once content grew.
    /// Measure right before showing so it always fits the current launcher.
    private func fitPopoverToContent() {
        guard let view = popover.contentViewController?.view else { return }
        popover.contentSize = view.fittingSize
    }

    @objc private func togglePopover() {
        if showQuitMenuIfRightClick() { return }
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = statusItem?.button {
            fitPopoverToContent()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            // Activation alone re-keys the app's previous key window (a launcher
            // or editor, possibly on another screen), yanking focus to that
            // screen. Key the popover so focus stays where the user clicked.
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    /// Shows the launcher popover anchored to the menu-bar item. Returns false if
    /// there's no status item to anchor to (menu bar hidden), so the caller can
    /// fall back to the floating window.
    @discardableResult
    func showPopover() -> Bool {
        guard let button = statusItem?.button else { return false }
        if !popover.isShown {
            fitPopoverToContent()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
        return true
    }

    @objc private func dismissPopover() {
        popover.performClose(nil)
    }
}

// MARK: - Window placement

/// Opens an editor window and guarantees it lands on the user's *current* Space.
///
/// SwiftUI's `openWindow` places a freshly created `WindowGroup` window on the
/// app's origin Space (the one the launcher first opened on), not the active
/// desktop. When a capture is triggered from another desktop, activating the app
/// then switches the user back to that origin Space — stranding them. This snaps
/// the new window to the active Space, focuses it, then restores normal Space
/// behavior so the editor afterwards stays wherever the user leaves it.
@MainActor
func openEditorOnActiveSpace(matching idFragment: String, _ open: () -> Void) {
    // The launcher window gives way to the editor but stays one click away
    // behind it — every editor open re-shows it without stealing focus.
    showLauncherWindow(bringToFront: false)
    let before = Set(NSApp.windows.map(\.windowNumber))
    open()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
        NSApp.activate(ignoringOtherApps: true)
        let newWindows = NSApp.windows.filter { !before.contains($0.windowNumber) }
        // Prefer the window matching this scene's id; if SwiftUI didn't stamp the
        // identifier, fall back to any window that appeared since `open()`.
        let matched = newWindows.filter { $0.identifier?.rawValue.contains(idFragment) == true }
        for window in (matched.isEmpty ? newWindows : matched) {
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.makeKeyAndOrderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                window.collectionBehavior.remove(.moveToActiveSpace)
            }
        }
    }
}

/// Re-shows the floating launcher window after a capture or when the last editor
/// closes. `bringToFront: false` leaves it behind the editor so focus stays on the
/// editor. `.canJoinAllSpaces` makes it appear on the user's current desktop, so
/// showing it never switches Spaces. Only acts when Settings shows the app in the
/// Dock — in menu-bar-only mode nothing is auto-shown (and the popover is only
/// ever shown by an explicit summon via the status item or shortcut).
@MainActor
func showLauncherWindow(bringToFront: Bool = true) {
    guard UserDefaults.standard.object(forKey: "displayModeDock") as? Bool ?? false else { return }
    let launchers = NSApp.windows.filter { $0.identifier?.rawValue.contains("launcher") == true }
    // One launcher window only — dock-icon reopens used to spawn duplicates;
    // keep the visible one and close the rest.
    guard let window = launchers.first(where: \.isVisible) ?? launchers.first else { return }
    launchers.filter { $0 !== window }.forEach { $0.close() }
    window.collectionBehavior.insert(.canJoinAllSpaces)
    if bringToFront {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    } else {
        window.orderBack(nil)
    }
}

// MARK: - File opening

func openFile(_ url: URL, appState: AppState) {
    let ext = url.pathExtension.lowercased()

    if FileExtensions.image.contains(ext) {
        guard let nsImage = NSImage(contentsOf: url),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return }
        let project = ScreenshotProject(image: cgImage)
        appState.addScreenshotProject(project)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.title.contains(project.suggestedFilename) }) {
                window.makeKeyAndOrderFront(nil)
            }
        }
        NotificationCenter.default.post(name: .openAnnotation, object: project.id)
    } else if FileExtensions.video.contains(ext) {
        Task {
            let asset = AVURLAsset(url: url)
            if let dur = try? await asset.load(.duration) {
                let project = VideoProject(fileURL: url, duration: CMTimeGetSeconds(dur))
                appState.addVideoProject(project)
                NotificationCenter.default.post(name: .openVideoEditor, object: project.id)
            }
        }
    }
}

// MARK: - Notification names

extension Notification.Name {
    static let openAnnotation = Notification.Name("openAnnotation")
    static let openVideoEditor = Notification.Name("openVideoEditor")
static let showLauncher = Notification.Name("showLauncher")
    static let dismissMenuBarPopover = Notification.Name("dismissMenuBarPopover")
    static let recordingPhaseChanged = Notification.Name("recordingPhaseChanged")
}
