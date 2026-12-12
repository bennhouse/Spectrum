import AppKit
import SwiftUI

/// A small window in the Studio Matte style: a 40 pt bar with the title in place of the title
/// bar, a hairline, then the content on `page`. Never resizable.
struct MatteWindow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @State private var window: NSWindow?
    @State private var size: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                DragArea()
                Text(title)
                    .font(.system(size: TypeScale.body, weight: .medium))
                    .foregroundStyle(Color.soft)
                    .allowsHitTesting(false)
            }
            .frame(height: WindowChrome.barHeight)
            Hairline()
            content
                .fixedSize()
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0; fit() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.page)
        }
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background(Color.window)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background(WindowHook(onWindow: { w in
            WindowChrome.configure(w)
            w.styleMask.remove(.resizable)
            window = w
            fit()
        }))
        // A reopened window is the same NSWindow, which SwiftUI may have given its title bar back:
        // apply the chrome again every time it becomes key (Reeder guide, section 17).
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let w = note.object as? NSWindow, w === window { WindowChrome.configure(w) }
        }
        .matteRoot()
    }

    /// The window is exactly the bar plus the content (the title bar it replaces takes no room),
    /// with its top edge kept where it is.
    private func fit() {
        guard let w = window, size.width > 0, size.height > 0 else { return }
        let target = CGSize(width: size.width, height: WindowChrome.barHeight + 1 + size.height)
        guard abs(w.frame.width - target.width) > 0.5 || abs(w.frame.height - target.height) > 0.5 else { return }
        DispatchQueue.main.async {
            w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - target.height, width: target.width, height: target.height), display: true)
            WindowChrome.placeLights(w)
        }
    }
}

/// Spek's keybindings (its manual), shown with F1 instead of opening a web page.
struct HelpView: View {
    private let menu: [(String, String)] = [
        ("⌘O", "Open a file (several, or a folder: batch analysis)."),
        ("⇧⌘O", "Batch analysis: cut-off, peak and clips of many files."),
        ("⌘S", "Save the spectrogram as an image file."),
        ("⌘L", "Linear or logarithmic frequency scale."),
        ("⌘0", "Show the whole file again after zooming."),
        ("⌘,", "Show the settings."),
        ("F1", "Show this help."),
        ("⇧F1", "Show the about window."),
    ]
    private let spectrogram: [(String, String)] = [
        ("c  C", "Change the audio channel."),
        ("f  F", "Change the DFT window function."),
        ("l  L", "Change the lower limit of the dynamic range in dBFS."),
        ("p  P", "Change the palette."),
        ("s  S", "Change the audio stream."),
        ("u  U", "Change the upper limit of the dynamic range in dBFS."),
        ("w  W", "Change the DFT window size."),
        ("Space", "Play or pause, from the cursor (or the start)."),
        ("Esc", "Stop and remove the cursor; without one, zoom out."),
    ]
    private let mouse: [(String, String)] = [
        ("Hover", "Read the time, frequency and level under the pointer."),
        ("Click", "Place the cursor there."),
        ("Double-click", "Play from there."),
        ("Drag", "Zoom: across for time, up and down for frequency."),
    ]

    var body: some View {
        MatteWindow(title: "Spectrum Help") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Spectrum generates a spectrogram for the input audio file. Drop a file on the window or the Dock icon, or open one with ⌘O.")
                    .font(.system(size: TypeScale.body))
                    .foregroundStyle(Color.soft)
                    .fixedSize(horizontal: false, vertical: true)
                section("Menu") { table(menu) }
                Hairline()
                section("Spectrogram") {
                    table(spectrogram)
                    Text("Lowercase goes forward, uppercase (with ⇧) goes back. The same commands are in the Spectrogram menu.")
                        .font(.system(size: TypeScale.small))
                        .foregroundStyle(Color.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Hairline()
                section("Mouse") { table(mouse) }
                Text("The badges in the bar tell whether the spectrum was cut by a lossy encoder (a hint, not proof) and show the peak level; clipped stretches are marked in red above the plot. Hover a badge for details.")
                    .font(.system(size: TypeScale.small))
                    .foregroundStyle(Color.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            .frame(width: 500, alignment: .leading)
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: TypeScale.large, weight: .semibold))
                .foregroundStyle(Color.strong)
            content()
        }
    }

    private func table(_ rows: [(String, String)]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            ForEach(rows, id: \.0) { r in
                GridRow {
                    Text(r.0)
                        .font(.system(size: TypeScale.body, design: .monospaced))
                        .foregroundStyle(Color.soft)
                        .frame(width: 100, alignment: .leading)
                    Text(r.1)
                        .font(.system(size: TypeScale.body))
                        .foregroundStyle(Color.strong)
                }
            }
        }
    }
}

/// Spek's Preferences held the language and the update check; here macOS sets the language and
/// nothing goes online, so Settings holds what the keys change, remembered between launches.
struct SettingsView: View {
    @ObservedObject private var model = Model.shared

    var body: some View {
        MatteWindow(title: "Settings") {
            VStack(alignment: .leading, spacing: 0) {
                SettingRow(label: "Palette") {
                    RaisedMenu(title: model.palette.name, minWidth: 130) {
                        ForEach(Palette.allCases, id: \.self) { p in check(p.name, model.palette == p) { model.palette = p } }
                    }
                    .frame(width: 130)
                }
                SettingRow(label: "Window function") {
                    RaisedMenu(title: model.window.name, minWidth: 130) {
                        ForEach(WindowFunction.allCases, id: \.self) { f in check(f.name, model.window == f) { model.window = f } }
                    }
                    .frame(width: 130)
                }
                SettingRow(label: "Window size") {
                    RaisedMenu(title: "\(1 << model.bits)", minWidth: 130) {
                        ForEach(Model.minBits...Model.maxBits, id: \.self) { b in check("\(1 << b)", model.bits == b) { model.bits = b } }
                    }
                    .frame(width: 130)
                }
                SettingRow(label: "Frequency scale", detail: "Logarithmic gives the lows more room (⌘L).") {
                    RaisedMenu(title: model.logScale ? "Logarithmic" : "Linear", minWidth: 130) {
                        check("Linear", !model.logScale) { model.logScale = false }
                        check("Logarithmic", model.logScale) { model.logScale = true }
                    }
                    .frame(width: 130)
                }
                SettingRow(label: "Dynamic range", detail: "Lower and upper limit, dBFS.") {
                    HStack(spacing: 10) {
                        dB(model.lower)
                        NeutralStepper(value: lowerBinding, range: Model.minRange...(model.upper - 1))
                        Text("to")
                            .font(.system(size: TypeScale.body))
                            .foregroundStyle(Color.quiet)
                            .fixedSize()
                        dB(model.upper)
                        NeutralStepper(value: upperBinding, range: (model.lower + 1)...Model.maxRange)
                    }
                }
                HStack {
                    Spacer()
                    RaisedButton(title: "Restore Defaults") { model.resetDefaults() }
                }
                .padding(.top, 14)
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 16)
            .frame(width: 500)
        }
    }

    /// A limit in dB, fixed width so the steppers never move.
    private func dB(_ v: Int) -> some View {
        Text("\(v) dB")
            .font(.system(size: TypeScale.body))
            .monospacedDigit()
            .foregroundStyle(Color.soft)
            .frame(width: 56, alignment: .trailing)
    }

    private var lowerBinding: Binding<Int> { Binding(get: { model.lower }, set: { model.lower = $0 }) }
    private var upperBinding: Binding<Int> { Binding(get: { model.upper }, set: { model.upper = $0 }) }

    /// A menu item with a tick on the current choice.
    private func check(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if on { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// One setting: label (and an optional note) on the left, the control on the right, a hairline below.
struct SettingRow<Control: View>: View {
    let label: String
    var detail: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.system(size: TypeScale.body))
                        .foregroundStyle(Color.strong)
                    if let detail {
                        Text(detail)
                            .font(.system(size: TypeScale.small))
                            .foregroundStyle(Color.quiet)
                    }
                }
                Spacer(minLength: 10)
                control()
            }
            .padding(.vertical, 9)
            Hairline()
        }
    }
}

/// Command-line test mode, no window:
///   Spectrum --render FILE OUT.png [WIDTH HEIGHT]
/// analyses FILE at the given window size (points, 2× pixels), prints the timings, writes the PNG.
@MainActor
enum CLI {
    static func render(_ args: [String]) {
        guard args.count >= 2 else { print("usage: Spectrum --render FILE OUT.png [WIDTH HEIGHT]"); exit(2) }
        let w = args.count > 2 ? Double(args[2]) ?? 640 : 640, h = args.count > 3 ? Double(args[3]) ?? 452 : 452
        _ = NSApplication.shared
        let t0 = Date()
        let view = SpectrogramNSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        let model = Model.shared
        view.onColumns = { _ in }
        // SPECTRUM_ZOOM="t0-t1" or "t0-t1,f0-f1" (seconds, Hz): renders a zoomed view (tests).
        var zoom = ProcessInfo.processInfo.environment["SPECTRUM_ZOOM"]
        model.persists = false
        if let l = ProcessInfo.processInfo.environment["SPECTRUM_LOG"] { model.logScale = l == "1" }
        model.onFinished = { elapsed in
            if let z = zoom {
                zoom = nil
                let parts = z.split(separator: ",").map { $0.split(separator: "-").compactMap { Double($0) } }
                let t = parts.first.flatMap { $0.count == 2 ? $0[0]...$0[1] : nil }
                let f = parts.count > 1 && parts[1].count == 2 ? parts[1][0]...parts[1][1] : nil
                model.zoom(time: t, freq: f)
                if t != nil { return }
            }
            print(String(format: "analysis %.3f s", elapsed))
            view.path = model.path; view.desc = model.desc; view.duration = model.duration
            view.sampleRate = model.sampleRate; view.image = model.image; view.palette = model.palette
            view.lower = model.lower; view.upper = model.upper
            view.timeRange = model.timeRange; view.freqView = model.frequencyView
            view.spectrogram = model.spectrogram; view.clips = model.levels?.clips ?? []
            Actions.write(view: view, to: URL(fileURLWithPath: args[1]))
            print(model.desc)
            if let v = model.verdict { print("verdict: \(v.short) - \(v.detail)") }
            if let l = model.levels { print("levels: \(l.short)") }
            print(String(format: "total %.3f s", Date().timeIntervalSince(t0)))
            exit(0)
        }
        model.open(URL(fileURLWithPath: args[0]))
        model.setColumns(Int((w - SpectrogramNSView.LPAD - SpectrogramNSView.RPAD) * 2))
        RunLoop.main.run()
    }
}
