import SwiftUI

enum FeedbackPreferenceKeys {
    static let audio = "feedback.audioEnabled"
    static let voice = "feedback.voiceEnabled"
    static let voiceSpeed = "feedback.voiceSpeed"
    static let haptics = "feedback.hapticsEnabled"
    static let intensity = "feedback.hapticIntensity"
}

enum GuidanceVoiceSpeed: String, CaseIterable {
    case slower = "Slower"
    case normal = "Normal"
    case fast = "Fast"

    var multiplier: Float {
        switch self {
        case .slower: 0.8
        case .normal: 1
        case .fast: 1.2
        }
    }
}

struct FeedbackSettingsView: View {
    var goBack: (() -> Void)?
    @AppStorage(FeedbackPreferenceKeys.audio) private var audio = true
    @AppStorage(FeedbackPreferenceKeys.voice) private var voice = true
    @AppStorage(FeedbackPreferenceKeys.voiceSpeed) private var speed = GuidanceVoiceSpeed.normal
    @AppStorage(FeedbackPreferenceKeys.haptics) private var haptics = true
    @AppStorage(FeedbackPreferenceKeys.intensity) private var intensity = 0.85

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text("Changes save as you go.").foregroundStyle(.white.opacity(0.76))
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("Spoken Guidance", isOn: $voice).font(.contour(.headline, weight: .semibold))
                    if voice {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Voice Speed").font(.contour(.headline, weight: .semibold)).accessibilityAddTraits(.isHeader)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 4) { speedOptions }
                                VStack(spacing: 4) { speedOptions }
                            }
                            .padding(4)
                            .background(ContourScreenStyle.background, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .contourCard()
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("Haptics", isOn: $haptics).font(.contour(.headline, weight: .semibold))
                    if haptics {
                        VStack(alignment: .leading, spacing: 14) {
                            LabeledContent("Intensity", value: intensity.formatted(.percent.precision(.fractionLength(0))))
                                .font(.contour(.headline, weight: .semibold))
                            Slider(value: $intensity, in: 0...1, step: 0.05) { Text("Haptic intensity") }
                                .accessibilityValue(intensity.formatted(.percent.precision(.fractionLength(0))))
                                .frame(minHeight: 44)
                            Text("Changes sustained vibration. The contact pulse stays at full strength.")
                                .font(.contour(.callout)).foregroundStyle(.secondary)
                        }
                        .contourCard()
                    }
                }
                Toggle("Guidance Sounds", isOn: $audio).font(.contour(.headline, weight: .semibold))
            }
            .padding(.horizontal, ContourScreenStyle.padding)
            .padding(.top, 12)
            .padding(.bottom, 36)
        }
        .background(ContourScreenStyle.background.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { ContourPageHeader(title: "Settings", goBack: goBack) }
        .toolbar(.hidden, for: .navigationBar)
        .tint(ContourScreenStyle.yellow)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var speedOptions: some View {
        ForEach(GuidanceVoiceSpeed.allCases, id: \.self) { option in
            Button { speed = option } label: {
                Text(option.rawValue)
                    .font(.contour(.callout, weight: .semibold))
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(speed == option ? ContourScreenStyle.ink : .white)
                    .background(speed == option ? ContourScreenStyle.yellow : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(speed == option ? [.isSelected] : [])
        }
    }
}
