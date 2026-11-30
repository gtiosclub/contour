import CoreText
import SwiftUI
import UIKit

enum ContourScreenStyle {
    static let background = Color(white: 0.055)
    static let card = Color(white: 0.17)
    static let yellow = Color(red: 1, green: 0.82, blue: 0)
    static let ink = Color(red: 0.04, green: 0.06, blue: 0.27)
    static let padding: CGFloat = 24
}

/// The app's typeface, Atkinson Hyperlegible Next, from the Braille Institute
/// under the SIL Open Font License (Fonts/OFL.txt). One variable font has every
/// weight.
nonisolated enum ContourFont {
    /// The font's default instance. `Font.weight` moves its weight axis.
    static let name = "AtkinsonHyperlegibleNext-Regular"

    /// Whether the bundled font can be used. The first read registers it, and
    /// ContourApp reads it at launch. If it can't, text stays in the system font.
    static let isAvailable: Bool = {
        for url in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                DebugTrace.log("font.register", ["file": url.lastPathComponent,
                    "error": error.map { ($0.takeRetainedValue() as Error).localizedDescription }])
            }
        }
        let available = UIFont(name: name, size: 17) != nil
        if !available { DebugTrace.log("font.unavailable", ["name": name]) }
        return available
    }()

    /// Titles use Iosevka Charon (SIL Open Font License, Fonts/OFL-IosevkaCharon.txt),
    /// as in the design system. Registered with the rest; nil falls back to the body face.
    static func titleName(bold: Bool) -> String? {
        _ = isAvailable
        let name = bold ? "IosevkaCharon-Bold" : "IosevkaCharon-Regular"
        return UIFont(name: name, size: 17) == nil ? nil : name
    }

    /// Each text style's size at the default text size, which `relativeTo:`
    /// scales from just as the system font does.
    static func size(of style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }
}

nonisolated extension Font {
    /// The app's typeface in a text style, scaled by Dynamic Type like the system
    /// font. All the app's text comes through here, so a face for titles would
    /// go here. Title styles use Iosevka Charon. The system's headline is semibold, so pass that to match it.
    static func contour(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        if [.largeTitle, .title, .title2, .title3].contains(style),
           let title = ContourFont.titleName(bold: [.semibold, .bold, .heavy, .black].contains(weight)) {
            return .custom(title, size: ContourFont.size(of: style), relativeTo: style)
        }
        guard ContourFont.isAvailable else { return .system(style, weight: weight) }
        return .custom(ContourFont.name, size: ContourFont.size(of: style), relativeTo: style).weight(weight)
    }
}

extension View {
    func contourCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ContourScreenStyle.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.32)) }
    }
}

struct ContourActionStyle: ButtonStyle {
    var primary = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.contour(.headline, weight: .semibold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .foregroundStyle(primary ? ContourScreenStyle.ink : .white)
            .background(primary ? ContourScreenStyle.yellow : ContourScreenStyle.card,
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(primary ? 0 : 0.40)) }
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
    }
}

struct ContourPageHeader: View {
    let title: String
    var goBack: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 10) {
            backButton
            Text(title)
                .font(.contour(.title, weight: .bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, ContourScreenStyle.padding)
        .padding(.vertical, 8)
        .background(ContourScreenStyle.background)
    }

    private var backButton: some View {
        Button {
            if let goBack { goBack() }
            else { dismiss() }
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 48, height: 48)
                .background(ContourScreenStyle.card, in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.55)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back")
    }
}

struct ContourCameraActionIcon: View {
    let symbol: String
    let diameter: CGFloat
    var fill: Color?
    var ink: Color = .white

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: diameter * 0.40, weight: .semibold))
            .foregroundStyle(ink)
            .frame(width: diameter, height: diameter)
            .background(fill ?? .white.opacity(0.12), in: Circle())
            .overlay { Circle().strokeBorder(ink.opacity(fill == nil ? 0.65 : 0), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}
