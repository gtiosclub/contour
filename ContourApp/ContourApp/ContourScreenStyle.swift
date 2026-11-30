import SwiftUI

enum ContourScreenStyle {
    static let background = Color(white: 0.055)
    static let card = Color(white: 0.17)
    static let yellow = Color(red: 1, green: 0.82, blue: 0)
    static let ink = Color(red: 0.04, green: 0.06, blue: 0.27)
    static let padding: CGFloat = 24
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
            .font(.headline)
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
                .font(.title.bold())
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
