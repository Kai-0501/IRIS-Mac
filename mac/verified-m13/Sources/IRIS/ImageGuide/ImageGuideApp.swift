import AppKit
import ImageGuideCore
import SwiftUI

@main
struct IRISApp: App {
    @NSApplicationDelegateAdaptor(ImageGuideMenuBar.self) private var menuBar
    @StateObject private var voiceSetup = ImageGuideVoiceSetup()
    // Keep the one-shot guard across popover and window recreation. Neither closure runs at launch.
    @StateObject private var postEvent = ImageGuidePostEventRequest(
        read: ImageGuideAccessDiagnostic.current, request: { CGRequestPostEventAccess() })

    var body: some Scene {
        Window("IRIS", id: "image-guide") {
            VStack(spacing: 0) {
                ImageGuideVoiceSetupRow(setup: voiceSetup)
                    .padding(.top, 12)
                ImageGuideGlobeSwitch(background: menuBar.background)
                ImageGuideCard()
                    .frame(minWidth: ImageGuideLayout.card.width, minHeight: ImageGuideLayout.card.height)
            }
            .background(ImageGuideDoorLink(door: menuBar.door).frame(width: 1, height: 1))
            .onChange(of: voiceSetup.status) { menuBar.background.refresh() }
            .toolbar { ImageGuideAccessButton(postEvent: postEvent) }
        }
        .defaultSize(width: ImageGuideLayout.card.width, height: ImageGuideLayout.card.height)
        .windowResizability(.contentMinSize)
        .manualGuide(door: menuBar.door)
    }
}

/// The toolbar click only reads the preflights. Closing drops the snapshot.
@MainActor private struct ImageGuideAccessButton: View {
    @ObservedObject var postEvent: ImageGuidePostEventRequest
    @State private var report: ImageGuideAccessDiagnostic?

    var body: some View {
        Button("Check Typing Access") { report = ImageGuideAccessDiagnostic.current() }
            .help("Show read-only checks for this IRIS process")
            .popover(item: $report) { snapshot in
                ImageGuideAccessPanel(postEvent: postEvent, result: snapshot)
                    .onDisappear { postEvent.cancel() }
            }
    }
}

@MainActor private struct ImageGuideAccessPanel: View {
    @ObservedObject var postEvent: ImageGuidePostEventRequest
    @State var result: ImageGuideAccessDiagnostic
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Typing access").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }
            Text(verbatim: result.summary).fontWeight(.medium)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                row("Chrome AX · " + ImageGuideAccessDiagnostic.Target.chrome.bundleIdentifier, result.chromeAX.rawValue)
                row("Post Event · this IRIS process", result.postEvent.rawValue)
                row("Control AX · " + ImageGuideAccessDiagnostic.Target.textEdit.bundleIdentifier, result.textEditAX.rawValue)
            }
            Text("These checks cannot confirm live access or delivery. Targeted Accessibility (AX) checks require macOS 27.3 or later.")
                .font(.callout).foregroundStyle(.secondary)
            requestControls
            Divider()
            Text("IRIS process and signing evidence").font(.headline)
            ScrollView {
                let process = result.emitter
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                    row("Bundle ID", process.bundleID)
                    row("PID", String(process.pid))
                    row("Executable", process.path)
                    row("Signing ID", process.signingID)
                    row("Team ID", process.teamID)
                    row("Signer", process.signer)
                    row("Designated requirement", process.requirement)
                    row("App Sandbox entitlement", process.sandboxEntitlement)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: postEvent.phase == .confirming ? 100 : 200)
            Text("Signing details are unverified. The entitlement alone cannot establish effective sandbox restrictions.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20).frame(width: 500)
    }

    @ViewBuilder private var requestControls: some View {
        switch postEvent.phase {
        case .idle:
            if postEvent.canBegin(for: result) {
                Button("Request Post Event Access…") { postEvent.begin(for: result) }
            }
        case .confirming:
            Text("Ask macOS for Post Event access?").font(.headline)
            Text("macOS may prompt. If granted, this IRIS process could synthesize input events beyond Chrome. This permission may be broader than targeted Accessibility (AX). The request sends no input.")
            Text("If the scope is unclear or macOS offers a full-Mac override, stop. Do not approve it. Review the scope separately.")
                .fontWeight(.medium)
            HStack {
                Button("Cancel", role: .cancel) { postEvent.cancel() }
                Spacer()
                Button("Confirm Post Event Request") {
                    if let refreshed = postEvent.confirm() { result = refreshed }
                }
            }
        case .checking:
            Text("Checking Post Event access…")
        case .requested:
            Text("Request made once this launch. After macOS responds, use Check Typing Access again. If needed, quit and reopen IRIS yourself and recheck. Do not repeat the request.")
                .font(.callout)
        }
    }

    private func row(_ name: String, _ value: String?) -> some View {
        GridRow {
            Text(verbatim: name).foregroundStyle(.secondary)
            Text(verbatim: value ?? "Unknown").fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Separate from both the read-only diagnostic and the runtime typing gate.
@MainActor final class ImageGuidePostEventRequest: ObservableObject {
    typealias Report = ImageGuideAccessDiagnostic
    enum Phase { case idle, confirming, checking, requested }

    @Published private(set) var phase: Phase = .idle
    private let read: () -> Report
    private let request: () -> Bool

    init(read: @escaping () -> Report, request: @escaping () -> Bool) {
        self.read = read
        self.request = request
    }

    // Only the isolated missing permission. Unknown AX (including older systems)
    // stays on hold. The TextEdit control never gates the request.
    private func eligible(_ report: Report) -> Bool {
        report.chromeAX == .granted && report.postEvent == .missing
    }

    func canBegin(for report: Report) -> Bool {
        phase == .idle && eligible(report)
    }

    func begin(for report: Report) {
        guard canBegin(for: report) else { return }
        phase = .confirming
    }

    func cancel() {
        if phase == .confirming { phase = .idle }
    }

    func confirm() -> Report? {
        guard phase == .confirming else { return nil }
        // Consume confirmation before any call that might reenter the UI.
        phase = .checking
        let fresh = read()
        guard eligible(fresh) else {
            phase = .idle
            return fresh
        }
        _ = request()
        let refreshed = read()
        phase = .requested
        return refreshed
    }
}

/// One-time voice setup, first in the window and independent of any image. The
/// button appears only if macOS has not decided, and it only lets macOS ask.
/// IRIS adds no dialog or window of its own.
@MainActor struct ImageGuideVoiceSetupRow: View {
    @ObservedObject var setup: ImageGuideVoiceSetup

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if setup.status == .needed {
                Button("Allow Voice Access…") { setup.allow() }
            }
            if setup.status != .granted {
                Text(verbatim: setup.status.message)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22).padding(.bottom, setup.status == .granted ? 0 : 10)
        .onAppear { setup.refresh() }
        // A changed permission decision shows when IRIS is next in front.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            setup.refresh()
        }
    }
}
