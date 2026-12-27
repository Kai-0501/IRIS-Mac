import ImageGuideCore
import SwiftUI

/// Automated check of the shared card, file admission, decoder, local reading and
/// lookup on one bundled image. It proves nothing about IRIS's file chooser, the
/// access that chooser grants, or consent.
@main
struct SyntheticSmokeApp: App {
    var body: some Scene {
        Window("IRIS · Synthetic Smoke", id: "synthetic-smoke") {
            SyntheticSmokeCard()
                .frame(minWidth: ImageGuideLayout.card.width, minHeight: ImageGuideLayout.card.height)
        }
        .defaultSize(width: ImageGuideLayout.card.width, height: ImageGuideLayout.card.height)
        .windowResizability(.contentMinSize)
    }
}

@MainActor struct SyntheticSmokeCard: View {
    @StateObject private var host = SyntheticSmokeHost()

    static let copy = ImageGuideCopy(
        badge: "SYNTHETIC SMOKE",
        introduction: "Automated check on one built-in generated image. No user files and no personal data.",
        action: "Load Synthetic Smoke Fixture",
        idle: "Load the built-in fixture to preview it. Reading starts right away.",
        choosing: "Loading the built-in fixture…",
        refused: "Session stopped. The smoke window must stay visible on an unlocked display.",
        voice: "Scripted voice: no microphone and no sound. Every recording becomes the same built-in question.")

    var body: some View {
        ImageGuideCard(host: host, copy: Self.copy) {
            Text(verbatim: "OCR starts since launch: \(host.recognitionStarts)")
                .font(.callout.monospaced())
                .accessibilityIdentifier("synthetic-smoke-ocr-starts")
        }
    }
}
