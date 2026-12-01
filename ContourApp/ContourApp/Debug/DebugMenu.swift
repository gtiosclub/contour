#if DEBUG
import ContourCore
import SwiftUI

/// Shares the app-owned camera. Diagnostics own subscriptions and leave its lifetime to the app.
struct DebugMenu: View {
    let camera: CameraService
    let pipeline: ContourPipeline
    @State private var savedScans = 0
    @State private var savedTraces = 0
    @State private var confirmingDelete = false
    @AppStorage(CookTimePlan.numbersFirstKey) private var numbersFirst = true
    @AppStorage(CookTimePlan.numbersFirstOverrideKey)
    private var numbersFirstOverride = CookTimePlan.numbersFirstOverrideDefault
    @AppStorage(ContourPipeline.straighterRouteKey) private var straighterRoute = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NavigationLink {
                    TrackingDebugView(camera: camera, pipeline: pipeline)
                } label: {
                    Label("Live Tracking", systemImage: "scope")
                }
                .buttonStyle(ContourActionStyle())

                if let reference = pipeline.panelReference, !reference.photo.data.isEmpty {
                    NavigationLink {
                        ScrollView { CapturedPanelReviewView(reference: reference).padding() }
                            .safeAreaInset(edge: .top, spacing: 0) { ContourPageHeader(title: "Last Scan") }
                            .toolbar(.hidden, for: .navigationBar)
                    } label: {
                        Label("Review Last Scan", systemImage: "photo")
                    }
                    .buttonStyle(ContourActionStyle(primary: false))
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text("Feedback").font(.headline).accessibilityAddTraits(.isHeader)
                    NavigationLink { TestExperienceView() } label: {
                        Label("Test Guidance Feedback", systemImage: "waveform")
                            .frame(minHeight: 44)
                    }
                }
                .contourCard()

                VStack(alignment: .leading, spacing: 14) {
                    Text("Microwave").font(.headline).accessibilityAddTraits(.isHeader)
                    Toggle("Panel has no Time Cook (numbers first)", isOn: $numbersFirst)
                        .frame(minHeight: 44)
                    Text("Cook times type the numbers, then Start. Only for a microwave where a quick tap on a number doesn't start cooking. A scan that reads Time Cook or a Magic Chef key still uses Time Cook.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Toggle("Use numbers first despite other labels", isOn: $numbersFirstOverride)
                        .frame(minHeight: 44)
                    Text("Enable only if tapping a number waits for Start. Labels such as Add 30 Sec and Memory can be present. A detected Time Cook key still comes first.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Toggle("Straighter route", isOn: $straighterRoute)
                        .frame(minHeight: 44)
                    Text("Experimental, off by default. Picks left, right, up or down by the panel's real shape, so a key below the finger gets Move down first. Once the finger is in the key's row or column, it goes straight along it to the key.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .contourCard()

                DisclosureGroup("Advanced") {
                    VStack(alignment: .leading, spacing: 12) {
                        NavigationLink { GuidanceStatusScenariosView() } label: {
                            Text("Tracking Status Scenarios").frame(minHeight: 44)
                        }
                        LabeledContent("Saved scans", value: "\(savedScans)")
                        LabeledContent("Traces on this phone", value: "\(savedTraces)")
                        if savedScans > 0 {
                            Button("Delete Saved Scans", role: .destructive) { confirmingDelete = true }
                                .frame(minHeight: 44)
                        }
                        ForEach(ContourPipeline.Component.allCases, id: \.self) { component in
                            LabeledContent(component.rawValue,
                                           value: pipeline.liveComponents.contains(component) ? "Live" : "Mocked")
                        }
                    }
                    .padding(.top, 12)
                }
                .contourCard()
            }
            .padding(ContourScreenStyle.padding)
        }
        .background(ContourScreenStyle.background.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { ContourPageHeader(title: "Developer Tools") }
        .toolbar(.hidden, for: .navigationBar)
        .tint(ContourScreenStyle.yellow)
        .preferredColorScheme(.dark)
        .confirmationDialog("Delete every saved scan? Copy them to the Mac first.",
                            isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                ScanArchive.shared.clear()
                savedScans = 0
            }
        }
        .onAppear {
            savedScans = ScanArchive.shared.count()
            savedTraces = DebugTrace.recorder.count()
        }
    }
}
#endif
