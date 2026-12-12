import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SpectrumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = Model.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Spectrum", id: "main") {
            ContentView()
        }
        .defaultSize(width: 640, height: 480)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { Actions.open() }.keyboardShortcut("o")
                Button("Batch Analysis…") { Actions.openBatch() }.keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save…") { Actions.save() }.keyboardShortcut("s").disabled(model.path == nil)
            }
            CommandGroup(replacing: .appInfo) {
                Button("About Spectrum") { Actions.about() }.keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF1FunctionKey)!)), modifiers: .shift)
            }
            CommandGroup(replacing: .help) {
                Button("Spectrum Help") { openWindow(id: "help") }.keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF1FunctionKey)!)), modifiers: [])
            }
            CommandMenu("Spectrogram") {
                Section {
                    Button("Next Channel") { model.key("c") }.keyboardShortcut("c", modifiers: [])
                    Button("Previous Channel") { model.key("C") }.keyboardShortcut("c", modifiers: .shift)
                    Button("Next Stream") { model.key("s") }.keyboardShortcut("s", modifiers: [])
                    Button("Previous Stream") { model.key("S") }.keyboardShortcut("s", modifiers: .shift)
                }
                Section {
                    Picker("Window Function", selection: $model.window) {
                        ForEach(WindowFunction.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    Button("Next Window Function") { model.key("f") }.keyboardShortcut("f", modifiers: [])
                    Button("Previous Window Function") { model.key("F") }.keyboardShortcut("f", modifiers: .shift)
                    Button("Larger Window") { model.key("w") }.keyboardShortcut("w", modifiers: [])
                    Button("Smaller Window") { model.key("W") }.keyboardShortcut("w", modifiers: .shift)
                }
                Section {
                    Button("Raise Upper Limit") { model.key("u") }.keyboardShortcut("u", modifiers: [])
                    Button("Lower Upper Limit") { model.key("U") }.keyboardShortcut("u", modifiers: .shift)
                    Button("Raise Lower Limit") { model.key("l") }.keyboardShortcut("l", modifiers: [])
                    Button("Lower Lower Limit") { model.key("L") }.keyboardShortcut("l", modifiers: .shift)
                }
                Section {
                    Toggle("Logarithmic Frequency Scale", isOn: $model.logScale).keyboardShortcut("l", modifiers: .command)
                    Button(model.hasCursor || model.isPlaying ? "Stop and Remove Cursor" : "Zoom Out") { model.escape() }
                        .keyboardShortcut(.escape, modifiers: [])
                        .disabled(!model.hasCursor && !model.isPlaying && !model.isZoomed)
                    Button("Reset Zoom") { model.resetZoom() }.keyboardShortcut("0", modifiers: .command).disabled(!model.isZoomed)
                }
                Section {
                    Button(model.isPlaying ? "Pause" : "Play") { model.playPause() }.keyboardShortcut(.space, modifiers: []).disabled(model.path == nil)
                }
                Section {
                    Picker("Palette", selection: $model.palette) {
                        ForEach(Palette.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    Button("Next Palette") { model.key("p") }.keyboardShortcut("p", modifiers: [])
                    Button("Previous Palette") { model.key("P") }.keyboardShortcut("p", modifiers: .shift)
                }
            }
        }

        Window("Batch Analysis", id: "batch") {
            BatchView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 840, height: 420)

        Window("Spectrum Help", id: "help") {
            HelpView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Settings {
            SettingsView()
                .scrollIndicators(.never)
        }
        .windowStyle(.hiddenTitleBar)
    }
}

struct ContentView: View {
    @ObservedObject private var model = Model.shared
    @State private var fullScreen = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, fullScreen: fullScreen)
            Hairline()
            SpectrogramView(model: model)
                .background(Color.page)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color.window)
        .background(WindowHook(onWindow: { WindowChrome.configure($0) }, onFullScreen: { fs in
            withAnimation(Motion.anim(Motion.standard)) { fullScreen = fs }
        }))
        .frame(minWidth: 400, minHeight: 340)
        .navigationTitle(model.fileName ?? "Spectrum")
        .modifier(DocumentProxy(path: model.path))
        .matteRoot()
        .onAppear {
            Batch.shared.show = { openWindow(id: "batch") }
            Batch.showMainHook = { openWindow(id: "main") }
        }
    }
}

/// 40 pt bar in place of the title bar (Studio Matte §5): Open and Save after the traffic lights,
/// Help on the right, the empty middle drags the window.
struct TopBar: View {
    @ObservedObject var model: Model
    let fullScreen: Bool
    @Environment(\.openWindow) private var openWindow

    @ViewBuilder private var verdictBadge: some View {
        if let v = model.verdict { StatusBadge(text: v.short, tone: v.tone, detail: v.detail) }
    }
    @ViewBuilder private var levelsBadge: some View {
        if let l = model.levels { StatusBadge(text: l.short, tone: l.tone, detail: l.detail) }
    }

    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "folder", size: 32, symbolSize: 15, label: "Open… (⌘O)") { Actions.open() }
            IconButton(symbol: "square.and.arrow.down", size: 32, symbolSize: 15, label: "Save… (⌘S)") { Actions.save() }
                .disabled(model.path == nil)
            IconButton(symbol: model.isPlaying ? "pause.fill" : "play.fill", size: 32, symbolSize: 13,
                       label: model.isPlaying ? "Pause (Space)" : "Play (Space)") { model.playPause() }
                .disabled(model.path == nil || model.duration <= 0)
            DragArea().frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    // Both badges, then the verdict only, then none when the window is narrow.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { verdictBadge; levelsBadge }.fixedSize()
                        verdictBadge.fixedSize()
                        Color.clear.frame(width: 0)
                    }
                    .padding(.horizontal, 8)
                }
            if model.isZoomed {
                IconButton(symbol: "arrow.down.left.and.arrow.up.right", size: 32, symbolSize: 13, label: "Reset Zoom (⌘0)") { model.resetZoom() }
            }
            IconButton(symbol: "tablecells", size: 32, symbolSize: 14, label: "Batch Analysis… (⇧⌘O)") { openWindow(id: "batch") }
            IconButton(symbol: "questionmark.circle", size: 32, symbolSize: 15, label: "Help (F1)") { openWindow(id: "help") }
        }
        .padding(.leading, fullScreen ? WindowChrome.fullScreenInset : WindowChrome.lightsWidth)
        .padding(.trailing, 10)
        .frame(height: WindowChrome.barHeight)
        .background(DragArea())
    }
}

extension View {
    /// The root of every window: always dark, white tint, no blue focus ring (Studio Matte §1).
    func matteRoot() -> some View {
        self.tint(.white)
            .focusEffectDisabled()
            .preferredColorScheme(.dark)
    }
}

@MainActor
enum Actions {
    // Spek's open dialog: audio files by default, any file allowed.
    nonisolated static let audioExtensions = ["3gp", "aac", "aif", "aifc", "aiff", "amr", "awb", "ape", "au", "dts", "flac", "flv", "gsm",
                                  "m4a", "m4p", "mp3", "mp4", "mp+", "mpc", "mpp", "oga", "ogg", "opus", "ra", "ram", "snd",
                                  "wav", "wma", "wv"]

    /// Open: one file shows its spectrogram; several files or a folder go to the batch analysis.
    static func open() {
        let panel = NSOpenPanel()
        panel.title = "Open File"
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        open(panel.urls)
    }

    static func openBatch() {
        let panel = NSOpenPanel()
        panel.title = "Batch Analysis"
        panel.message = "Choose audio files or folders to analyse."
        panel.prompt = "Analyse"
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        Batch.shared.add(panel.urls)
    }

    static func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var dir: ObjCBool = false
        if urls.count == 1, FileManager.default.fileExists(atPath: urls[0].path, isDirectory: &dir), !dir.boolValue {
            Model.shared.open(urls[0])
        } else {
            Batch.shared.add(urls)
        }
    }

    static func save() {
        guard let view = MainView.current, let path = Model.shared.path else { return }
        let panel = NSSavePanel()
        panel.title = "Save Spectrogram"
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = (path as NSString).lastPathComponent + ".png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(view: view, to: url)
    }

    static func write(view: NSView, to url: URL) {
        // No mouse readout, selection or playhead in the file.
        let spec = view as? SpectrogramNSView
        spec?.exporting = true
        defer { spec?.exporting = false; spec?.needsDisplay = true }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        // Opaque background so the PNG reads the same outside the app.
        view.cacheDisplay(in: view.bounds, to: rep)
        let w = rep.pixelsWide, h = rep.pixelsHigh
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let img = rep.cgImage else { return }
        ctx.setFillColor(NSColor.mattePage.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return }
        let png = NSBitmapImageRep(cgImage: out)
        png.size = view.bounds.size
        try? png.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func about() {
        let credits = NSMutableAttributedString(string:
            "A native macOS version of Spek, the acoustic spectrum analyser.\n\n" +
            "Spek © 2010–2023 Alexander Kojevnikov and contributors: Andreas Cadhalpun, Colin Watson, Daniel Hams, " +
            "Elias Ojala, Fabian Deutsch, Guillaume Fourrier, Jakov Smolic, Jonathan Gonzalez V, Matteo Bini, Mike Wang, " +
            "Simon Ruderich, Stefan Kost, Thibault North, Wyatt J. Brown. Artwork by Olga Vasylevska.\n\n" +
            "Licensed under the GNU GPL v3. Decoding by FFmpeg.",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            // Studio Matte: always dark, whatever the system appearance.
            NSApp.appearance = NSAppearance(named: .darkAqua)
            Snapshots.startIfRequested()
            // `Spectrum FILE` opens it, as `spek FILE`.
            let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
            if let p = args.first, FileManager.default.fileExists(atPath: p) { Model.shared.open(URL(fileURLWithPath: p)) }
            if let p = ProcessInfo.processInfo.environment["SPECTRUM_OPEN"] { Model.shared.open(URL(fileURLWithPath: p)) }
            // SPECTRUM_PLAYTEST=seconds: plays one second from there once the file is analysed (tests).
            if let t = ProcessInfo.processInfo.environment["SPECTRUM_PLAYTEST"].flatMap(Double.init) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    let m = Model.shared
                    m.play(at: t)
                    print("play: \(m.isPlaying) at \(m.playhead ?? -1)")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        print("after 1 s: playing \(m.isPlaying) at \(m.playhead ?? -1)")
                        m.pause()
                        print("paused: \(m.isPlaying) at \(m.playhead ?? -1)")
                        fflush(stdout)
                    }
                }
            }
            // SPECTRUM_BATCH=path:path…: starts a batch analysis (tests).
            if let b = ProcessInfo.processInfo.environment["SPECTRUM_BATCH"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Batch.shared.add(b.split(separator: ":").map { URL(fileURLWithPath: String($0)) }) }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Actions.open(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--render" {
    MainActor.assumeIsolated { CLI.render(Array(CommandLine.arguments.dropFirst(2))) }
} else {
    SpectrumApp.main()
}

/// The file's proxy icon in the title bar, only when a file is open.
struct DocumentProxy: ViewModifier {
    let path: String?
    func body(content: Content) -> some View {
        if let path { content.navigationDocument(URL(fileURLWithPath: path)) } else { content }
    }
}
