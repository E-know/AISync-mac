// Hallmark · v2.0.0 · redesign: full · scope: app · theme: Ultraviolet, native adaptation
// Critique: hierarchy and specificity lead; paired file comparison is the signature.
// Native controls and system typography preserve macOS focus, keyboard and accessibility behavior.
import AppKit
import SwiftUI

enum AppTheme {
    static let accent = color(0x6544C0, 0xB39AF4)
    static let canvas = color(0xFAF9FC, 0x1C1A22)
    static let sidebar = color(0xEEEBF5, 0x25212E)
    static let surface = color(0xF0EDF6, 0x292530)
    static let field = color(0xFDFCFE, 0x211E28)
    static let separator = color(0xDCD7E6, 0x48404F)
    static let ink = color(0x282332, 0xF0ECF6)
    static let muted = color(0x696174, 0xBBB2C8)
    static let success = color(0x2D7058, 0x8BCBAE)
    static let warning = color(0x926017, 0xE4BC78)
    static let danger = color(0xAF3E51, 0xEEA0AA)
    static let removed = color(0xFAE9ED, 0x432B34)
    static let added = color(0xE6F2EB, 0x223C31)
    static let selectedInk = Color.white

    static let pageTitle = Font.system(size: 30, weight: .semibold)
    static let sectionTitle = Font.system(size: 18, weight: .semibold)
    static let body = Font.system(size: 15)
    static let caption = Font.system(size: 13)
    static let code = Font.system(size: 14, design: .monospaced)
    static let brandTitle = Font.system(size: 22, weight: .semibold)
    static let brandSymbol = Font.system(size: 30, weight: .medium)
    static let panelRadius: CGFloat = 12
    static let controlRadius: CGFloat = 7
    static let pagePadding: CGFloat = 28

    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((value >> 16) & 255) / 255,
                           green: Double((value >> 8) & 255) / 255,
                           blue: Double(value & 255) / 255, alpha: 1)
        })
    }
}

extension Button where Label == Text {
    // macOS bordered buttons use the control's font unless the title sets its own.
    init(actionTitle: LocalizedStringKey, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { Text(actionTitle).font(AppTheme.body) }
    }
}

struct PageHeading: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(AppTheme.pageTitle).foregroundStyle(AppTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(AppTheme.body).foregroundStyle(AppTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: systemImage)
                .font(AppTheme.sectionTitle).foregroundStyle(AppTheme.ink)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(AppTheme.surface, in: .rect(cornerRadius: AppTheme.panelRadius))
    }
}

struct ProviderLabel: View {
    let provider: ProviderID

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: provider == .codex ? "terminal" : "chevron.left.forwardslash.chevron.right")
                .resizable().scaledToFit().frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(provider.title)
        }
    }
}
