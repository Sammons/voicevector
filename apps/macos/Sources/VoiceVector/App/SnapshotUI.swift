import AppKit
import SwiftUI

/// `VoiceVector --snapshot-ui <dir> [light|dark]` renders the settings sheet
/// and each settings pane offscreen to PNGs, then exits. The app draws its own
/// views, so no screen-recording permission is involved — this is how UI layout
/// gets reviewed (and regression-checked) from the CLI.
@MainActor
enum SnapshotUI {
    static func run(outputDir: String, appearance: String?) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        switch appearance?.lowercased() {
        case "light": app.appearance = NSAppearance(named: .aqua)
        case "dark": app.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        Keychain.offlineForSnapshots = true
        let state = AppState()
        let dir = URL(fileURLWithPath: (outputDir as NSString).expandingTildeInPath,
                      isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let sheet = NSSize(width: SettingsTab.Layout.sheetWidth,
                           height: SettingsTab.Layout.sheetHeight)
        let paneWidth = sheet.width - 24
        snapshot(SettingsView(), state: state, size: sheet, to: dir, name: "settings")
        // Panes render taller than the sheet so scrolled-away content is visible.
        snapshot(pane(DictationSettings()), state: state,
                 size: NSSize(width: paneWidth, height: 900), to: dir, name: "dictation")
        snapshot(pane(ProvidersSettings()), state: state,
                 size: NSSize(width: paneWidth, height: 500), to: dir, name: "providers")
        snapshot(pane(FoldersSettings()), state: state,
                 size: NSSize(width: paneWidth, height: 500), to: dir, name: "folders")
        snapshot(pane(GeneralSettings()), state: state,
                 size: NSSize(width: paneWidth, height: 700), to: dir, name: "general")
        snapshot(pane(MultiMachineSettings()), state: state,
                 size: NSSize(width: paneWidth, height: 800), to: dir, name: "machines")
        snapshot(pane(AboutSettings()), state: state,
                 size: NSSize(width: paneWidth, height: 620), to: dir, name: "about")
        print("snapshots written to \(dir.path)")
        exit(0)
    }

    private static func pane<V: View>(_ view: V) -> some View {
        view.padding(12).background(Color(nsColor: .windowBackgroundColor))
    }

    /// Capture a live window's content — used by `--snapshot-live`, which
    /// drives the real window and sheet instead of hosting views directly.
    static func capture(_ window: NSWindow, to dir: URL, name: String) {
        guard let view = window.contentView else {
            print("snapshot \(name): window has no content view")
            return
        }
        view.wantsLayer = true
        window.display()
        write(view, size: view.bounds.size, to: dir, name: name)
    }

    private static func snapshot<V: View>(_ view: V, state: AppState, size: NSSize,
                                          to dir: URL, name: String) {
        let host = NSHostingView(rootView: AnyView(view.environmentObject(state)))
        host.frame = NSRect(origin: .zero, size: size)
        // SwiftUI draws into CALayers; a plain `cacheDisplay` of the view only
        // picks up AppKit-drawn chrome and leaves every label blank. Rendering
        // the backing layer is what captures the real pixels.
        host.wantsLayer = true
        let window = NSWindow(contentRect: host.frame,
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        // Keep it off every display; the layer renders regardless.
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        // Let SwiftUI finish its async layout/render passes.
        for _ in 0..<40 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        window.display()
        write(host, size: size, to: dir, name: name)
        window.orderOut(nil)
    }

    /// Render `view`'s backing layer to a PNG.
    private static func write(_ view: NSView, size: NSSize, to dir: URL, name: String) {
        let scale: CGFloat = 2
        guard let layer = view.layer,
              let context = CGContext(data: nil,
                                      width: Int(size.width * scale),
                                      height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else {
            print("snapshot \(name): no drawing context")
            return
        }
        // Paint the window background first: SwiftUI leaves it to the window,
        // so without it dark-mode labels land as white-on-transparent.
        var background = NSColor.windowBackgroundColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            background = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)
                ?? NSColor.windowBackgroundColor
        }
        context.setFillColor(background.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))

        // The hosting view's geometry is flipped; undo it so the PNG isn't.
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        layer.render(in: context)
        if let image = context.makeImage(),
           let png = NSBitmapImageRep(cgImage: image)
            .representation(using: NSBitmapImageRep.FileType.png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}

/// `VoiceVector --snapshot-live <dir>` is the same idea one level closer to
/// reality: it builds the **real** main window and presents the Settings sheet
/// through SwiftUI's own sheet machinery, then captures each tab.
///
/// It deliberately skips everything `AppDelegate` starts — the hotkey event
/// tap, notification authorization, the peer listener, update checks — because
/// those are the only parts that can raise a TCC or firewall prompt, and a
/// modal prompt would hang an unattended run. Nothing here calls a prompting
/// API, and the capture renders the app's own layers, so no Screen Recording
/// permission is involved either.
@MainActor
enum SnapshotLive {
    static func run(outputDir: String, appearance: String?) -> Never {
        let app = NSApplication.shared
        // .accessory: no Dock icon, no activation, nothing stolen from the
        // user's current app.
        app.setActivationPolicy(.accessory)
        switch appearance?.lowercased() {
        case "light": app.appearance = NSAppearance(named: .aqua)
        case "dark": app.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        let dir = URL(fileURLWithPath: (outputDir as NSString).expandingTildeInPath,
                      isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        Keychain.offlineForSnapshots = true
        let state = AppState()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable,
                                          .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.title = "VoiceVector"
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: AnyView(MainView(dictation: state.dictation).environmentObject(state)))
        // Off every display: the layer renders anyway, and the user's screen
        // stays untouched.
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        settle()
        SnapshotUI.capture(window, to: dir, name: "live-main")

        state.showSettings = true
        settle()
        guard let sheet = window.attachedSheet else {
            print("snapshot-live: the settings sheet never attached")
            exit(1)
        }
        for tab in SettingsTab.allCases {
            state.settingsTab = tab
            settle()
            SnapshotUI.capture(sheet, to: dir, name: "live-settings-\(tab.rawValue)")
        }
        print("live snapshots written to \(dir.path)")
        exit(0)
    }

    /// Let SwiftUI finish its async layout/render passes.
    private static func settle(seconds: Double = 1.0) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }
}
