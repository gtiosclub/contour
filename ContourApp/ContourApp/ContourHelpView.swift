import SwiftUI

struct ContourHelpView: View {
    let camera: CameraService
    let preparePractice: () async -> Void
    let goBack: () -> Void
    let readStatus: () -> Void
    let developerTools: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Scan the whole control panel. Then tap Ask, Type Instead, or Buttons to choose a target.")
                    .font(.contour(.body))
                NavigationLink {
                    LivePracticeView(camera: camera, prepare: preparePractice)
                } label: {
                    Label("Start Tutorial", systemImage: "play.circle")
                }
                .buttonStyle(ContourActionStyle())
                Button(action: readStatus) { Label("Read Current Status", systemImage: "info.circle") }
                    .buttonStyle(ContourActionStyle(primary: false))
                if let developerTools {
                    Divider().padding(.top, 8)
                    Button(action: developerTools) {
                        Label("Developer Tools", systemImage: "wrench.and.screwdriver")
                            .font(.contour(.callout, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(ContourScreenStyle.padding)
        }
        .background(ContourScreenStyle.background.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { ContourPageHeader(title: "Help", goBack: goBack) }
        .toolbar(.hidden, for: .navigationBar)
        .tint(ContourScreenStyle.yellow)
        .preferredColorScheme(.dark)
    }
}
