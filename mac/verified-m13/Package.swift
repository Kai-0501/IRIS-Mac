// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "IRIS",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "IRIS", targets: ["IRIS"]),
        .executable(name: "IRISSyntheticSmoke", targets: ["IRISSyntheticSmoke"])
    ],
    targets: [
        // One folder, two disjoint memberships. Each file is excluded from exactly
        // one side, so SwiftPM rejects a new file until it is assigned.
        .target(name: "ImageGuideCore", path: "Sources/IRIS/ImageGuide",
                exclude: ["ImageGuideApp.swift", "ImageGuideBackground.swift", "ImageGuideCapture.swift", "ImageGuideChromeFixture.swift",
                          "ImageGuideGlobe.swift", "ImageGuideLive.swift", "ImageGuideMenuBar.swift",
                          "ImageGuidePillSession.swift", "ImageGuideTextEdit.swift", "ImageGuideVoice.swift"]),
        .executableTarget(name: "IRIS", dependencies: ["ImageGuideCore"], path: "Sources/IRIS/ImageGuide",
                          exclude: ["ImageGuideCard.swift", "ImageGuideController.swift",
                                    "ImageGuideHost.swift", "ImageGuideInput.swift",
                                    "ImageGuidePNG.swift", "ImageGuideReasoner.swift",
                                    "ImageGuideSnapshot.swift", "ImageGuideWorker.swift"]),
        // Test-only app, never shipped inside IRIS. Packaging copies the one image in
        // Resources into it, so no generated bundle accessor or build path is involved.
        .executableTarget(name: "IRISSyntheticSmoke", dependencies: ["ImageGuideCore"],
                          exclude: ["Resources"]),
        .testTarget(name: "IRISTests", dependencies: ["IRIS", "ImageGuideCore"],
                    sources: ["ImageGuideBackgroundTests.swift", "M11FixtureTyping.swift", "ImageGuideChromeTypingTests.swift", "ImageGuideChromeFixtureTests.swift", "ImageGuideControllerTests.swift",
                              "M13ChromeEvidenceTests.swift", "ImageGuideGlobeTests.swift", "ImageGuideInputTests.swift",
                              "ImageGuideMenuBarTests.swift", "ImageGuideSnapshotTests.swift",
                              "ImageGuideTextEditTests.swift", "ImageGuideVoiceSetupTests.swift"]),
        .testTarget(name: "IRISSyntheticSmokeTests", dependencies: ["IRISSyntheticSmoke", "ImageGuideCore"])
    ]
)
