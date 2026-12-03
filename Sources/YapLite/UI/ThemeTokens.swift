import AppKit
import SwiftUI

/// Warm Graphite + Recorder Ember design system (derived via unslop tokens).
/// Automatically adapts between dark anodized-graphite and warm-paper light appearances.
enum YapTheme {
    private static func adaptive(darkHex: UInt32, lightHex: UInt32, alpha: CGFloat = 1.0) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? darkHex : lightHex
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        })
    }

    // MARK: - Surfaces (Warm Graphite Ramp)

    /// Deepest surface: table background, menu bar popover shell (`#121110` / `#F2EFE9`)
    static let deepSurface = adaptive(darkHex: 0x121110, lightHex: 0xF2EFE9)
    /// Reading canvas: transcript & notes sheet (`#171614` / `#FAF8F4`)
    static let canvas = adaptive(darkHex: 0x171614, lightHex: 0xFAF8F4)
    /// Card / control surface (`#1E1C1A` / `#FFFFFF`)
    static let card = adaptive(darkHex: 0x1E1C1A, lightHex: 0xFFFFFF)
    /// Raised / active row / segmented active thumb (`#272420` / `#EAE4DA`)
    static let raised = adaptive(darkHex: 0x272420, lightHex: 0xEAE4DA)
    /// Subtle hover step (`#1C1A18` / `#ECE7DF`)
    static let hover = adaptive(darkHex: 0x1C1A18, lightHex: 0xECE7DF)
    /// Quiet 8% hairline border
    static let hairline = adaptive(darkHex: 0xEFECE6, lightHex: 0x1C1917, alpha: 0.08)
    /// Slightly stronger 14% keycap / control border
    static let controlBorder = adaptive(darkHex: 0xEFECE6, lightHex: 0x1C1917, alpha: 0.14)

    // MARK: - Three Text Roles

    /// Primary ink (`#EFECE6` / `#1C1917`)
    static let inkPrimary = adaptive(darkHex: 0xEFECE6, lightHex: 0x1C1917)
    /// Secondary ink (`#A8A298` / `#57534E`)
    static let inkSecondary = adaptive(darkHex: 0xA8A298, lightHex: 0x57534E)
    /// Muted meta, timestamps & icons (`#7D776E` / `#78716C`)
    static let inkMuted = adaptive(darkHex: 0x7D776E, lightHex: 0x78716C)

    // MARK: - Single Accent & Semantic Tones

    /// Recorder Ember (`#E06336` / `#C84E23`) - reserved for active selection, live recording & speaker lead
    static let ember = adaptive(darkHex: 0xE06336, lightHex: 0xC84E23)
    /// Off-white primary button fill on dark (`#EFECE6` / `#1C1917`)
    static let primaryButtonFill = adaptive(darkHex: 0xEFECE6, lightHex: 0x1C1917)
    static let primaryButtonInk = adaptive(darkHex: 0x141312, lightHex: 0xFAF8F4)

    /// Toned semantic colors
    static let positive = adaptive(darkHex: 0x4CC38A, lightHex: 0x16A34A)
    static let danger = adaptive(darkHex: 0xE5484D, lightHex: 0xDC2626)

    // MARK: - Unified Typography Scale (New York Editorial Serif + SF Pro UI + Strict SF Mono)

    enum Font {
        /// 26pt New York editorial serif for empty-state hero moments (echoes OnlyOffline Vault)
        static let hero = SwiftUI.Font.system(size: 26, weight: .regular, design: .serif)
        /// 18pt New York editorial serif for window/sheet/popover titles (`Preferences`, `OO Brief`)
        static let title = SwiftUI.Font.system(size: 18, weight: .medium, design: .serif)
        /// 15pt New York editorial serif for document/brief headings
        static let subheading = SwiftUI.Font.system(size: 15, weight: .medium, design: .serif)
        /// 13pt SF Pro medium for card headers, active labels, and primary buttons
        static let cardTitle = SwiftUI.Font.system(size: 13, weight: .medium, design: .default)
        /// 13pt SF Pro regular for standard UI controls, table cells, and input fields
        static let body = SwiftUI.Font.system(size: 13, weight: .regular, design: .default)
        /// 14pt SF Pro regular for long-form transcript and brief reading
        static let reading = SwiftUI.Font.system(size: 14, weight: .regular, design: .default)
        /// 12pt SF Pro medium for compact toolbar/segmented controls
        static let control = SwiftUI.Font.system(size: 12, weight: .medium, design: .default)
        /// 12pt SF Pro regular for secondary UI controls
        static let controlRegular = SwiftUI.Font.system(size: 12, weight: .regular, design: .default)
        /// 11.5pt SF Pro with monospaced digits for quota lines, helper copy, and version strings (no SF Mono prose)
        static let caption = SwiftUI.Font.system(size: 11.5, weight: .regular, design: .default).monospacedDigit()
        /// 11.5pt SF Pro medium with monospaced digits for status feedback and badges
        static let captionMedium = SwiftUI.Font.system(size: 11.5, weight: .medium, design: .default).monospacedDigit()
        /// 11.5pt SF Mono strictly for timestamps (`[02:14]`), shortcut keycaps, CLI paths, and raw license keys
        static let mono = SwiftUI.Font.system(size: 11.5, weight: .regular, design: .monospaced)
        /// 11pt SF Mono medium for keycap badges
        static let monoBadge = SwiftUI.Font.system(size: 11, weight: .medium, design: .monospaced)
    }

    /// Speaker distinction within the warm studio world (Speaker 1 gets Ember, others get calm warm neutrals/ochre/sage)
    static func speakerColor(for speakerId: String) -> Color {
        let digits = speakerId.filter(\.isNumber)
        let idx = max(0, (Int(digits) ?? 1) - 1)
        switch idx % 4 {
        case 0:
            return ember
        case 1:
            return adaptive(darkHex: 0xD4A259, lightHex: 0x9A6B21) // Warm brass
        case 2:
            return adaptive(darkHex: 0x6BA38B, lightHex: 0x2F6F55) // Studio sage
        default:
            return inkPrimary
        }
    }
}

// MARK: - Signature Hardware Keycap Badge

struct KeycapBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(YapTheme.Font.monoBadge)
            .foregroundStyle(YapTheme.inkSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(YapTheme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
            )
    }
}

// MARK: - Segmented Studio dB Meter (Moment 1)

struct SegmentedStudioMeter: View {
    let label: String
    let level: Float
    private let segmentCount = 18

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(YapTheme.Font.mono)
                .foregroundStyle(YapTheme.inkMuted)
                .frame(width: 44, alignment: .leading)

            GeometryReader { geo in
                let gap: CGFloat = 2
                let totalGaps = gap * CGFloat(segmentCount - 1)
                let segW = max(2, (geo.size.width - totalGaps) / CGFloat(segmentCount))
                let litCount = Int((min(1, max(0, level)) * Float(segmentCount)).rounded())

                HStack(spacing: gap) {
                    ForEach(0..<segmentCount, id: \.self) { idx in
                        let isLit = idx < litCount
                        let isPeak = idx >= segmentCount - 4
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(
                                isLit
                                    ? (isPeak ? YapTheme.ember : YapTheme.inkPrimary.opacity(0.85))
                                    : YapTheme.inkPrimary.opacity(0.08)
                            )
                            .frame(width: segW, height: 8)
                    }
                }
            }
            .frame(height: 8)
        }
        .frame(height: 16)
    }
}

// MARK: - Quiet Segmented Switcher (Nested Radius: outer 8, pad 2 -> inner 6)

struct QuietSegmentedPicker<T: Hashable & Identifiable>: View {
    let options: [T]
    @Binding var selection: T
    let title: (T) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let active = (selection == option)
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(active ? YapTheme.Font.control : YapTheme.Font.controlRegular)
                        .foregroundStyle(active ? YapTheme.inkPrimary : YapTheme.inkMuted)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(active ? YapTheme.raised : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(YapTheme.deepSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(YapTheme.hairline, lineWidth: 1)
        )
    }
}
