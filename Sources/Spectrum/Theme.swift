// "Studio Matte" (linee_guida_estetica_studio_matte.md, from Morphit): one dark, opaque theme of neutral greys
// (R = G = B), white text, no system blue. Colour only where it is data or a minimal state.
import AppKit
import SwiftUI

enum TypeScale {
    static let title: CGFloat = 18
    static let popup: CGFloat = 18
    static let large: CGFloat = 14
    static let body: CGFloat = 13
    static let small: CGFloat = 11
    static let micro: CGFloat = 10
}

// MARK: - Palette (§2)

extension Color {
    /// Deepest plane: wells, empty tracks, fields.
    static let well = Color(white: 0.06)
    /// Top bar, status bar, sidebar, frame.
    static let window = Color(white: 0.09)
    /// Main work area: batch list, panels.
    static let page = Color(white: 0.12)
    /// Odd rows and empty-area continuation stripes (2 % white over `page`).
    static let stripe = Color.white.opacity(0.02)
    /// Selected row: flat, square, edge to edge.
    static let selection = Color.white.opacity(0.12)
    /// Text fields, chosen segments, secondary buttons, handles.
    static let raised = Color(white: 0.165)
    static let raisedHover = Color(white: 0.20)
    /// The one colour of every 1 pt line.
    static let line = Color.white.opacity(0.09)
    static let edge = Color.line
    /// Focused field, active frame, panel edges.
    static let lineStrong = Color.white.opacity(0.18)
    static let shadow = Color.black.opacity(0.5)
    /// Titles, main items, active values.
    static let strong = Color(white: 0.94)
    /// Secondary text, button symbols at rest, labels.
    static let soft = Color(white: 0.68)
    /// Metadata, placeholders, counters, units.
    static let quiet = Color(white: 0.44)
    /// Disabled foreground.
    static let disabled = Color.white.opacity(0.24)

    // Functional states, desaturated (only where strictly needed).
    static let positive = Color(hex: 0x6BA38A)
    static let caution = Color(hex: 0xC9A45C)
    static let danger = Color(hex: 0xC96A63)

    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

extension NSColor {
    static let matteWindow = NSColor(white: 0.09, alpha: 1)
    /// The same greys for what AppKit draws (the spectrogram, the saved PNG): fixed values, so
    /// the picture is the same in the app, in the file and from `--render`.
    static let mattePage = NSColor(white: 0.12, alpha: 1)
    static let matteStrong = NSColor(white: 0.94, alpha: 1)
    static let matteSoft = NSColor(white: 0.68, alpha: 1)
    static let matteQuiet = NSColor(white: 0.44, alpha: 1)
    static let matteLine = NSColor(white: 1, alpha: 0.09)
    static let matteLineStrong = NSColor(white: 1, alpha: 0.18)
    static let matteDanger = NSColor(srgbRed: 0xC9 / 255.0, green: 0x6A / 255.0, blue: 0x63 / 255.0, alpha: 1)
}

extension View {
    /// A control on the `raised` plane: opaque fill, 1 pt `line` edge, no shadow (§3).
    func raised<S: InsettableShape>(_ shape: S, strong: Bool = false) -> some View {
        background(
            shape.fill(strong ? Color.raisedHover : Color.raised)
                .overlay(shape.strokeBorder(Color.line, lineWidth: 1))
        )
    }
}

enum Motion {
    static let standard = Animation.timingCurve(0.3, 0, 0.2, 1, duration: 0.22)
    static let hover = Animation.easeOut(duration: 0.12)

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func anim(_ normal: Animation) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : normal
    }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(Color.line)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

// MARK: - Buttons (§7)

/// Text button: `soft`, `strong` on 7 % white when hovered.
struct QuietButton: View {
    let title: String
    var symbol: String? = nil
    var size: CGFloat = TypeScale.body
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: max(10, size - 1), weight: .medium))
                }
                Text(title)
                    .font(.system(size: size, weight: .medium))
            }
            .foregroundStyle(!isEnabled ? Color.disabled : (hover ? Color.strong : Color.soft))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(isEnabled && hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// Secondary (raised, 1 pt edge) or primary (light fill, dark text) button. Never system blue.
struct RaisedButton: View {
    let title: String
    var size: CGFloat = TypeScale.body
    var primary: Bool = false
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            Group {
                if primary {
                    Text(title)
                        .foregroundStyle(Color(hex: 0x121212).opacity(isEnabled ? 1 : 0.6))
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(shape.fill(isEnabled ? (hover ? Color.white : Color.strong) : Color.strong.opacity(0.35)))
                } else {
                    Text(title)
                        .foregroundStyle(isEnabled ? Color.strong : Color.quiet)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .raised(shape, strong: isEnabled && hover)
                }
            }
            .font(.system(size: size, weight: .medium))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// Round symbol button: top bar 32 pt / 15 pt symbol, inline 24-26 pt. `soft`, `strong` on 10 % white.
struct IconButton: View {
    let symbol: String
    var size: CGFloat = 26
    var symbolSize: CGFloat = 12
    var weight: Font.Weight = .medium
    var rotation: Double = 0
    let label: String
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: weight))
                .rotationEffect(.degrees(rotation))
                .foregroundStyle(!isEnabled ? Color.disabled : (hover ? Color.strong : Color.soft))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(isEnabled && hover ? 0.10 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// Round symbol menu matching `IconButton`.
/// Raised neutral pop-up menu (template, format and parameter pickers).
struct RaisedMenu<Content: View>: View {
    let title: String
    var minWidth: CGFloat? = nil
    var maxWidth: CGFloat? = nil
    var compact: Bool = false
    @ViewBuilder let content: () -> Content
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Menu {
            content()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: TypeScale.body, weight: .medium))
                    .foregroundStyle(isEnabled ? Color.strong : Color.quiet)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: maxWidth, alignment: .leading)
                    .fixedSize(horizontal: maxWidth == nil, vertical: true)
                if minWidth != nil { Spacer(minLength: 4) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isEnabled ? Color.soft : Color.disabled)
            }
            .padding(.horizontal, compact ? 9 : 10)
            .padding(.vertical, compact ? 4 : 5)
            .frame(minWidth: minWidth)
            .raised(shape, strong: isEnabled && hover)
            .contentShape(shape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: minWidth == nil, vertical: true)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}


/// Compact neutral stepper (- / value / +) for integer parameters.
struct NeutralStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var labelText: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let labelText {
                Text(labelText)
                    .font(.system(size: TypeScale.body))
                    .monospacedDigit()
                    .foregroundStyle(Color.soft)
            }
            HStack(spacing: 0) {
                stepBtn("minus", disabled: value <= range.lowerBound) { value = max(range.lowerBound, value - 1) }
                Hairline(vertical: true).frame(height: 14)
                stepBtn("plus", disabled: value >= range.upperBound) { value = min(range.upperBound, value + 1) }
            }
            .raised(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private func stepBtn(_ sym: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: sym)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(disabled ? Color.disabled : Color.soft)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .disabled(disabled)
    }
}

