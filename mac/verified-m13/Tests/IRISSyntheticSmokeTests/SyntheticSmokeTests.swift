import AppKit
import XCTest
@testable import ImageGuideCore
@testable import IRISSyntheticSmoke

/// The packaged image, read from the checkout because a test bundle has no app resources.
private func checkoutFixture() -> SyntheticSmokeFixture {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/IRISSyntheticSmoke/Resources")
        .appendingPathComponent(SyntheticSmokeFixture.name).path
    // Admission refuses a path through a link, which a temporary checkout can have.
    guard let real = realpath(path, nil) else { return SyntheticSmokeFixture(location: nil) }
    defer { free(real) }
    return SyntheticSmokeFixture(location: URL(fileURLWithPath: String(cString: real), isDirectory: false))
}

/// Offline. The real fixture, file admission and decoder run, but the reader is
/// scripted, so no test starts Vision. The window is never ordered onto the screen.
@MainActor final class SyntheticSmokeHostTests: XCTestCase {
    @MainActor private final class Rig {
        var scope = SyntheticSmokeScope(visible: true, consoleUsable: true, hidden: false, attachedSheet: false)
        var available = true
        var reads: [(image: CGImage, finish: @MainActor (ImageGuideEvidence?) -> Void)] = []
        var pick = ImageGuidePick.line(0)
        var prompts: [ImageGuidePrompt] = []
        let window: NSWindow
        private(set) lazy var host = SyntheticSmokeHost(
            probe: { [unowned self] _ in self.scope },
            reader: { [unowned self] image, _, _, finish in
                guard self.available else { return false }
                self.reads.append((image, finish))
                return true
            },
            reasoner: { [unowned self] prompt in
                self.prompts.append(prompt)
                return self.pick
            },
            fixture: checkoutFixture())
        private(set) lazy var guide = ImageGuideController(environment: host)

        init() {
            _ = NSApplication.shared
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            host.window = window
        }

        /// Waits until the fixture passed or failed admission and decoding.
        func settle() async throws {
            let limit = ContinuousClock.now + .seconds(10)
            while guide.phase == .validating, ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        /// The same automatic file route as IRIS: one action, then the reading.
        func load() async throws -> ImageGuideController.Ticket {
            let starts = host.recognitionStarts
            guide.choose()
            XCTAssertEqual(guide.phase, .validating)
            XCTAssertEqual(host.recognitionStarts, starts)
            try await settle()
            XCTAssertEqual(guide.phase, .reading)
            XCTAssertEqual(host.recognitionStarts, starts + 1)
            return try XCTUnwrap(guide.ticket)
        }
    }

    private let evidence = ImageGuideEvidence.reduce(count: 1) { _ in ("Quarterly Summary", 0.98) }

    private func assertEmpty(_ guide: ImageGuideController, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(guide.ticket, file: file, line: line)
        XCTAssertNil(guide.image, file: file, line: line)
        XCTAssertNil(guide.answer, file: file, line: line)
        XCTAssertEqual(guide.query, "", file: file, line: line)
        XCTAssertFalse(guide.hasSession, file: file, line: line)
    }

    func testFixtureIsExactAndUsesTheSharedAdmissionAndDecoder() throws {
        let fixture = checkoutFixture()
        XCTAssertEqual(fixture.load { false }, .failure(.stopped))
        XCTAssertEqual(SyntheticSmokeFixture(location: nil).load { true }, .failure(.unreadable))
        let bytes = try fixture.load { true }.get()
        let raster = try XCTUnwrap(ImageGuidePNG.decode(bytes) { true })
        XCTAssertEqual(raster.width, 1000)
        XCTAssertEqual(raster.height, 300)
        var changed = bytes
        changed[changed.count - 1] ^= 1
        XCTAssertNil(SyntheticSmokeFixture.verified(changed))
        XCTAssertNil(SyntheticSmokeFixture.verified(bytes + Data([0])))
        XCTAssertNil(SyntheticSmokeFixture.verified(Data()))
    }

    func testLoadReadsThePreviewedRasterOnceWithoutConfirmThenLookupAndClear() async throws {
        let rig = Rig(), guide = rig.guide
        XCTAssertEqual(rig.host.recognitionStarts, 0)
        let ticket = try await rig.load()
        let shown = try XCTUnwrap(guide.image)
        guide.confirm(ticket) // nothing is left to confirm
        XCTAssertEqual(rig.host.recognitionStarts, 1)
        XCTAssertEqual(rig.reads.count, 1)
        XCTAssertTrue(rig.reads.first?.image === shown)
        rig.reads.first?.finish(evidence)
        XCTAssertEqual(guide.phase, .ready)

        guide.edit("Quarterly Summary", for: ticket)
        guide.ask(ticket)
        XCTAssertEqual(guide.answer, .match("Quarterly Summary"))
        guide.resetQuery(ticket)
        XCTAssertNil(guide.answer)
        guide.edit("open Quarterly Summary", for: ticket)
        guide.ask(ticket)
        XCTAssertNil(guide.answer)
        XCTAssertEqual(guide.grounding, .settled(.abstain))
        XCTAssertTrue(rig.prompts.isEmpty) // neither the exact line nor the command reached the model

        guide.clear()
        assertEmpty(guide)
        guide.confirm(ticket)
        rig.reads.first?.finish(evidence)
        XCTAssertEqual(guide.phase, .empty)
        XCTAssertEqual(rig.host.recognitionStarts, 1)
        assertEmpty(guide)
    }

    /// The model is scripted here. Only a run of the app reaches the real one.
    func testAskIRISUsesTheFinishedReadingThroughTheSameController() async throws {
        let rig = Rig(), guide = rig.guide
        let ticket = try await rig.load()
        guide.ask(ticket) // still reading
        XCTAssertNil(guide.grounding)
        rig.reads.first?.finish(evidence)
        guide.edit("What is the quarterly summary?", for: ticket)
        let outcomes: [(ImageGuidePick, ImageGuideGrounding)] = [
            (.line(0), .settled(.match("Quarterly Summary"))), (.nothing, .settled(.abstain)), (.unavailable, .unavailable)
        ]
        for (pick, expected) in outcomes {
            rig.pick = pick
            guide.ask(ticket)
            let limit = ContinuousClock.now + .seconds(10)
            while guide.grounding == .asking, ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(guide.grounding, expected)
        }
        XCTAssertEqual(rig.prompts.map(\.lines), Array(repeating: ["Quarterly Summary"], count: 3))
        XCTAssertEqual(rig.host.recognitionStarts, 1) // no second reading
        guide.clear()
        XCTAssertNil(guide.grounding)
        assertEmpty(guide)
    }

    /// The app's own scripted voice, through the same controller as IRIS.
    func testScriptedVoiceAsksAboutTheFinishedReadingAndClearEndsIt() async throws {
        XCTAssertNotNil(SyntheticSmokeCard.copy.voice)
        let rig = Rig(), guide = rig.guide
        let ticket = try await rig.load()
        guide.listen(ticket) // still reading
        XCTAssertEqual(guide.hearing, .idle)
        rig.reads.first?.finish(evidence)
        let outcomes: [(ImageGuidePick, ImageGuideGrounding)] = [
            (.line(0), .settled(.match("Quarterly Summary"))), (.nothing, .settled(.abstain))
        ]
        for (pick, expected) in outcomes {
            rig.pick = pick
            guide.listen(ticket)
            XCTAssertEqual(guide.hearing, .recording)
            XCTAssertEqual(guide.query, "")
            guide.finishListening(ticket)
            XCTAssertEqual(guide.query, SyntheticSmokeHost.spokenQuestion)
            XCTAssertNil(guide.grounding) // waits for Ask IRIS
            guide.ask(ticket)
            let limit = ContinuousClock.now + .seconds(10)
            while guide.grounding == .asking, ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(guide.grounding, expected)
        }
        XCTAssertEqual(rig.host.recognitionStarts, 1)
        guide.listen(ticket)
        guide.clear()
        guide.finishListening(ticket)
        XCTAssertEqual(guide.hearing, .idle)
        assertEmpty(guide)
    }

    func testClearDropsAStaleReadAndANewSessionGetsItsOwnOneRead() async throws {
        let rig = Rig(), guide = rig.guide
        let old = try await rig.load()
        guide.clear()
        let fresh = try await rig.load()
        XCTAssertNotEqual(fresh, old)
        rig.reads.first?.finish(evidence)
        rig.reads.first?.finish(nil)
        guide.confirm(old)
        XCTAssertEqual(guide.ticket, fresh)
        XCTAssertEqual(guide.phase, .reading)
        XCTAssertEqual(rig.host.recognitionStarts, 2)
        guide.clear()
        assertEmpty(guide)
    }

    func testEveryWindowOrConsoleLossRefusesAndRevokes() async throws {
        let losses: [(inout SyntheticSmokeScope) -> Void] = [
            { $0.visible = false }, { $0.consoleUsable = false }, { $0.hidden = true }, { $0.attachedSheet = true }
        ]
        for lose in losses {
            let rig = Rig(), guide = rig.guide
            let original = rig.scope
            lose(&rig.scope)
            guide.choose()
            XCTAssertEqual(guide.phase, .stopped(.foregroundUnsafe))
            rig.scope = original
            guide.choose()
            lose(&rig.scope) // while the fixture is checked: no reading may start
            try await rig.settle()
            XCTAssertEqual(guide.phase, .stopped(.foregroundUnsafe))
            XCTAssertEqual(rig.host.recognitionStarts, 0)
            rig.scope = original
            let ticket = try await rig.load()
            lose(&rig.scope)
            guide.check()
            XCTAssertEqual(guide.phase, .stopped(.foregroundUnsafe))
            rig.scope = original
            guide.confirm(ticket)
            rig.reads.first?.finish(evidence)
            XCTAssertEqual(guide.phase, .stopped(.foregroundUnsafe))
            XCTAssertEqual(rig.host.recognitionStarts, 1)
            assertEmpty(guide)
        }
        let unowned = Rig()
        unowned.host.window = nil
        unowned.guide.choose()
        XCTAssertEqual(unowned.guide.phase, .stopped(.foregroundUnsafe))
    }

    func testAdapterRefusesUnissuedSelectionsOtherRastersAndRepeats() async throws {
        // Without the controller, which would start the reading before these checks.
        let rig = Rig(), host = rig.host, session = UUID()
        let later = ContinuousClock.now + .seconds(60)
        XCTAssertFalse(host.validate(ImageGuideSelection(), session: UUID(), until: later) { _ in XCTFail() })
        XCTAssertTrue(host.authorizeAction(session))
        var selected: ImageGuideSelection?, raster: CGImage?
        host.choose(session) { selected = try? $0.get() }
        let token = try XCTUnwrap(selected)
        XCTAssertFalse(host.validate(ImageGuideSelection(), session: session, until: later) { _ in XCTFail() })
        XCTAssertTrue(host.validate(token, session: session, until: later) { raster = try? $0.get() })
        XCTAssertFalse(host.validate(token, session: session, until: later) { _ in XCTFail() })
        let limit = ContinuousClock.now + .seconds(10)
        while raster == nil, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        let shown = try XCTUnwrap(raster)
        let bytes = try checkoutFixture().load { true }.get()
        let other = try XCTUnwrap(ImageGuidePNG.decode(bytes) { true })
        XCTAssertFalse(host.recognize(other, session: session, until: later) { _ in XCTFail() })
        XCTAssertFalse(host.recognize(shown, session: UUID(), until: later) { _ in XCTFail() })
        XCTAssertEqual(host.recognitionStarts, 0)
        XCTAssertTrue(host.recognize(shown, session: session, until: later) { _ in })
        XCTAssertFalse(host.recognize(shown, session: session, until: later) { _ in XCTFail() })
        XCTAssertEqual(host.recognitionStarts, 1)
        XCTAssertEqual(rig.reads.count, 1)
        host.dismiss(session)
    }

    func testCardOffersNoWindowCaptureAndTheHostRefusesIt() {
        XCTAssertNil(SyntheticSmokeCard.copy.capture)
        let rig = Rig()
        XCTAssertFalse(rig.host.expectsHandoff)
        rig.guide.choose(.window)
        XCTAssertEqual(rig.guide.phase, .stopped(.captureFailed))
        XCTAssertEqual(rig.host.recognitionStarts, 0)
        assertEmpty(rig.guide)
    }

    func testBusyWorkerIsNotCountedOrRetried() async throws {
        let rig = Rig()
        rig.available = false
        rig.guide.choose()
        try await rig.settle()
        XCTAssertEqual(rig.guide.phase, .stopped(.workerUnavailable))
        rig.available = true
        rig.guide.check()
        XCTAssertEqual(rig.host.recognitionStarts, 0)
        XCTAssertTrue(rig.reads.isEmpty)
        assertEmpty(rig.guide)
    }
}

/// Source and manifest membership. Compiled products still need the artifact
/// checks in M1-SYNTHETIC-SMOKE.md.
final class SyntheticSmokeBoundaryTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func files(_ folder: String) throws -> [String: String] {
        let base = root.appendingPathComponent(folder)
        let walk = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
        var found: [String: String] = [:]
        for case let file as URL in walk where file.pathExtension == "swift" {
            found[file.lastPathComponent] = try String(contentsOf: file, encoding: .utf8)
        }
        return found
    }

    /// The declaration of one target, up to the next target.
    private func target(_ name: String) throws -> String {
        let manifest = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        return try XCTUnwrap(manifest.components(separatedBy: "arget(name: ").first { $0.hasPrefix("\"" + name + "\"") })
    }

    private func quoted(after label: String, in text: String) throws -> [String] {
        let start = try XCTUnwrap(text.range(of: label + ": ["))
        let list = try XCTUnwrap(text[start.upperBound...].components(separatedBy: "]").first)
        return list.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
    }

    private let capture = "ImageGuideCapture.swift"
    private let voice = "ImageGuideVoice.swift"
    private let menuBar = "ImageGuideMenuBar.swift"
    private let globe = "ImageGuideGlobe.swift"
    private let background = "ImageGuideBackground.swift"
    private let textEdit = "ImageGuideTextEdit.swift"
    private let chrome = "ImageGuideChromeFixture.swift"
    private let adapter: Set<String> = ["ImageGuideApp.swift", "ImageGuideCapture.swift", "ImageGuideChromeFixture.swift",
                                        "ImageGuideBackground.swift", "ImageGuideGlobe.swift",
                                        "ImageGuideLive.swift", "ImageGuideMenuBar.swift", "ImageGuidePillSession.swift",
                                        "ImageGuideTextEdit.swift", "ImageGuideVoice.swift"]
    private let admission = "ImageGuideInput.swift"
    private let reasoner = "ImageGuideReasoner.swift"

    /// One file may name the system model. It gives it no tool and keeps no conversation.
    func testOnlyTheReasonerReachesTheOnDeviceModel() throws {
        let production = try files("Sources/IRIS/ImageGuide")
        let source = try XCTUnwrap(production[reasoner])
        for single in ["LanguageModelSession(model: SystemLanguageModel.default, tools: [],", ".respond(to: "] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        for (name, other) in production where name != reasoner {
            for route in ["LanguageModel", "GenerationSchema"] { XCTAssertFalse(other.contains(route), name + ": " + route) }
        }
        XCTAssertTrue(try XCTUnwrap(production["ImageGuideLive.swift"]).contains("await ImageGuideReasoner.shared.pick(prompt)"))
    }

    func testManifestGivesEachExecutableOnlyItsOwnAdapter() throws {
        XCTAssertEqual(try quoted(after: "dependencies", in: target("IRISSyntheticSmoke")), ["ImageGuideCore"])
        XCTAssertEqual(try quoted(after: "dependencies", in: target("IRIS")), ["ImageGuideCore"])
        XCTAssertFalse(try target("ImageGuideCore").contains("dependencies"))
        for name in ["IRIS", "ImageGuideCore"] {
            XCTAssertTrue(try target(name).contains("path: \"Sources/IRIS/ImageGuide\""), name)
        }
        XCTAssertEqual(try quoted(after: "exclude", in: target("IRISSyntheticSmoke")), ["Resources"])
        for name in ["IRIS", "ImageGuideCore"] {
            XCTAssertFalse(try target(name).contains("IRISM1SmokeFixture"), name)
        }
        let kept = Set(try quoted(after: "exclude", in: target("ImageGuideCore")))
        let shared = Set(try quoted(after: "exclude", in: target("IRIS")))
        XCTAssertEqual(kept, adapter)
        XCTAssertTrue(kept.isDisjoint(with: shared))
        XCTAssertEqual(kept.union(shared), Set(try files("Sources/IRIS/ImageGuide").keys))
        let manifest = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        for setting in ["unsafeFlags", ".define(", "swiftSettings"] { XCTAssertFalse(manifest.contains(setting), setting) }
        // Two apps, one shared module, two test targets. Nothing else is declared.
        XCTAssertEqual(manifest.components(separatedBy: ".executable(").count, 3)
        XCTAssertEqual(manifest.components(separatedBy: "arget(name: ").count, 6)
        for removed in ["LabCore", "PracticeOCR", "FnReleaseTalk", "ChromeHistoryReadOnly", "AXProbe", "Swooplet",
                        "resources:", "linkerSettings", ".package(", ".plugin(", ".binaryTarget("] {
            XCTAssertFalse(manifest.contains(removed), removed)
        }
    }

    /// One file may name the capture framework and only the explicit Fn path may
    /// list metadata. Neither route opens a stream or requests permission.
    func testOnlyTheCaptureAdapterReachesTheSystemPicker() throws {
        let production = try files("Sources/IRIS/ImageGuide")
        let source = try XCTUnwrap(production[capture])
        for needed in ["allowedPickerModes = .singleWindow", "allowsChangingSelectedContent = false",
                       "excludedBundleIDs = [ownBundle]", "present(using: .window)", "showsCursor = false",
                       "capturesAudio = false", "ignoreShadowsSingleWindow = true", "@available(macOS 15.2, *)"] {
            XCTAssertTrue(source.contains(needed), needed)
        }
        for single in ["SCScreenshotManager.captureImage(", ".present(", "picker.add(", "CGPreflightScreenCaptureAccess()", "SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)", "SCContentFilter(desktopIndependentWindow: window)"] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        for route in ["SCStream(", "startCapture", "addStreamOutput", "SCRecording", "RequestScreenCapture",
                      ".title", "applicationName", "activate(", "makeKey", "orderFront",
                      "NSApp", "FileManager", "FileHandle", "write(", "Pasteboard", "Logger", "os_log", "NSLog",
                      "print(", "getenv", "CommandLine", "#if", "Timer", "while "] {
            XCTAssertFalse(source.contains(route), route)
        }
        for needed in ["guard Self.automaticPermitted", "guard !automaticInFlight, gate.isIdle",
                       "owner != getpid(), valid()", "window.owningApplication?.processID == owner",
                       "Self.facts(filter).admitted",
                       "guard valid(), Self.automaticPermitted", "configuration.capturesAudio = false"] {
            XCTAssertTrue(source.contains(needed), needed)
        }
        // The Fn path reads the front-to-back list once, metadata only, and lets the
        // shared selector decide. Window names are never read anywhere.
        for single in ["CGWindowList", "CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)",
                       "ImageGuideListedWindow.list", "ImageGuideActiveWindow.choose(", "$0.windowID == chosen"] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        for route in ["windows.count == 1", "window = windows.first,", "kCGWindowName", "kCGWindowOwnerName", "CreateImage",
                      ".optionAll", "optionIncludingWindow", "SCContentFilter(display"] {
            XCTAssertFalse(source.contains(route), route)
        }
        for (name, other) in production {
            for route in ["kCGWindowName", "kCGWindowOwnerName", "kCGWindowSharingState", "kCGWindowMemoryUsage"] {
                XCTAssertFalse(other.contains(route), name + ": " + route)
            }
        }
    }

    /// One file may name the microphone and recognizer. It must require
    /// on-device recognition, keep no audio, and is reached from one place only.
    func testOnlyTheVoiceAdapterReachesTheMicrophoneAndItRequiresOnDeviceRecognition() throws {
        let production = try files("Sources/IRIS/ImageGuide")
        let source = try XCTUnwrap(production[voice])
        for single in ["recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {",
                       "request.requiresOnDeviceRecognition = true", "requiresOnDeviceRecognition =",
                       ".recognitionTask(with: request)", ".installTap(", ".removeTap(", "engine.start()",
                       "if ContinuousClock.now < limit { request.append(buffer) }",
                       "SFSpeechRecognizer.requestAuthorization", "AVCaptureDevice.requestAccess(for: .audio)"] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        for route in ["SFSpeechURL", "URL", "AssetInventory", "SpeechAnalyzer", "SpeechTranscriber", "AVCaptureSession",
                      "AVAudioRecorder", "AVAudioFile", "AVAudioPlayer", "AVAsset", "toBufferCallback", "FileManager",
                      "FileHandle", "write(", "Pasteboard", "Logger", "os_log", "NSLog", "print(", "getenv",
                      "CommandLine", "ProcessInfo", "UserDefaults", "NSApp", "#if", "while "] {
            XCTAssertFalse(source.contains(route), route)
        }
        for (name, other) in production where name != voice && name != "ImageGuideLive.swift" && name != "ImageGuidePillSession.swift" {
            let remainder = name == background ? other.replacingOccurrences(of: "ImageGuideVoice.grants", with: "") : other
            XCTAssertFalse(remainder.contains("ImageGuideVoice."), name)
            XCTAssertFalse(other.contains("ImageGuideVoice("), name)
        }
        // Access is requested only inside the session's own listen request.
        let live = try XCTUnwrap(production["ImageGuideLive.swift"])
        for single in ["ImageGuideVoice()", "ImageGuideVoice.requestAccess()", "voice.listen("] {
            XCTAssertEqual(live.components(separatedBy: single).count, 2, single)
        }
        let pill = try XCTUnwrap(production["ImageGuidePillSession.swift"])
        for single in ["ImageGuideVoice()", "voice.listen(", "ImageGuideCapture.shared.captureCurrent(",
                       "ImageGuideWorker.shared.recognize(", "ImageGuideReasoner.shared.answer(", "driver.capture(",
                       "driver.listen(", "driver.recognize(", "driver.answer("] {
            XCTAssertEqual(pill.components(separatedBy: single).count, 2, single)
        }
        for forbidden in ["requestAccess()", "CGWindowList", "AXUIElement", "NSOpenPanel", "UserDefaults", "FileManager", "Logger",
                          "print(", "NSLog", "URLSession", "ScreenCaptureKit", "AVAudio", "SFSpeech"] {
            XCTAssertFalse(pill.contains(forbidden), forbidden)
        }
        XCTAssertTrue(pill.contains("ImageGuideVoice.access == .granted"))
        XCTAssertTrue(pill.contains("driver.silence()"))
        XCTAssertTrue(pill.contains("evidence = nil"))
        XCTAssertTrue(pill.contains("Self.current == nil") == false) // exclusion lives only in the voice adapter
        XCTAssertTrue(source.contains("Self.current == nil"))

        // The one-time setup reuses the existing request and can reach nothing that records.
        let setup = try XCTUnwrap(source.components(separatedBy: "final class ImageGuideVoiceSetup").last)
        XCTAssertEqual(source.components(separatedBy: "final class ImageGuideVoiceSetup").count, 2)
        for single in ["await ImageGuideVoice.requestAccess()", "guard disclosed, !asked, status == .needed else { return nil }",
                       "await request()"] {
            XCTAssertEqual(setup.components(separatedBy: single).count, 2, single)
        }
        for route in ["listen(", "finish(", "installTap", "engine", "Engine", "recognitionTask", "SFSpeechRecognizer(",
                      "AVCaptureDevice", "requestAuthorization", "ImageGuideCapture", "ImageGuideWorker", "Screen",
                      "AXUIElement", "AXIsProcess", "UserDefaults", "Settings.", "x-apple"] {
            XCTAssertFalse(setup.contains(route), route)
        }
        // Only the IRIS window holds the setup, and only its button asks.
        let app = try XCTUnwrap(production["ImageGuideApp.swift"])
        for single in ["@StateObject private var voiceSetup = ImageGuideVoiceSetup()", "ImageGuideVoiceSetupRow(setup: voiceSetup)",
                       "Button(\"Allow Voice Access…\") { setup.allow() }", "setup.allow()",
                       "if setup.status == .needed {"] {
            XCTAssertEqual(app.components(separatedBy: single).count, 2, single)
        }
        for route in ["sheet", "alert(", "NSAlert", "Window(\"IRIS Setup", "WindowGroup", "openWindow", "requestAccess"] {
            XCTAssertFalse(app.contains(route), route)
        }
        for (name, other) in production where name != voice && name != "ImageGuideApp.swift" {
            XCTAssertFalse(other.contains("ImageGuideVoiceSetup"), name)
        }
    }

    /// Only Fn opens a nonactivating pill session. Presentation of the guide
    /// requires an explicit open. The pill itself cannot reach native adapters.
    func testOnlyTheMenuBarFileSummonsTheWindowAndItReachesNothingElse() throws {
        let production = try files("Sources/IRIS/ImageGuide")
        let source = try XCTUnwrap(production[menuBar])
        for single in ["NSStatusBar.system.statusItem(", "guard item == nil else { return }", "self.item = item",
                       "let menu = NSMenu()", "item.menu = menu", "action: #selector(clicked)", "app.activate()",
                       "app.setActivationPolicy(.accessory)", "background.start()", "background.terminate()",
                       "content.defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled)",
                       "window.orderFrontRegardless()", "openWindow(id: \"image-guide\")", "openWindow(",
                       "let shown = pill.toggle(owner:", "session.start(", "session.cancel()", "panel.orderFrontRegardless()",
                       "NSEvent.mouseLocation", "panel.level = .floating",
                       "private lazy var workspace = NSWorkspace.shared.notificationCenter", ".nonactivatingPanel",
                       "override var canBecomeKey: Bool { false }", "override var canBecomeMain: Bool { false }"] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        XCTAssertEqual(source.components(separatedBy: "NSWorkspace.shared.frontmostApplication?.processIdentifier").count, 4)
        let summon = try XCTUnwrap(source.components(separatedBy: "private func summon() {").last?
            .components(separatedBy: "private func openFullWindow()").first)
        for route in ["activate(", "door.present", "makeKey", "openWindow", "unhide("] {
            XCTAssertFalse(summon.contains(route), route)
        }
        let launch = try XCTUnwrap(source.components(separatedBy: "func applicationWillFinishLaunching").last?
            .components(separatedBy: "private func updateStatus").first)
        for route in ["activate(", "door.present", "openFullWindow", "summon()", "toggle(", "makeKey", "unhide("] {
            XCTAssertFalse(launch.contains(route), route)
        }
        XCTAssertEqual(source.components(separatedBy: "setActivationPolicy").count, 2)
        XCTAssertEqual(source.components(separatedBy: "NSMenu").count, 4) // delegate, one menu, update
        for route in ["Carbon", "HotKey", "CGEvent", "Monitor", "Timer", "while ", "NSPopover",
                      "MenuBarExtra", "NSRunningApplication", ".windows",
                      "windowNumber", "orderFront(", "OrderFront(", "NSOpenPanel", "ImageGuideCard",
                      "NSButton", "ImageGuideLive", "ImageGuideController", "ImageGuideCapture", "ImageGuideVoice",
                      "ImageGuideWorker", "ImageGuideReasoner", "ScreenCaptureKit", "CGWindowList", "ScreenCaptureAccess",
                      "SCScreenshotManager", "SCShareableContent", "AXUIElement", "AVAudio", "SFSpeech",
                      "FileManager", "FileHandle", "write(", "Pasteboard", "os_log", "NSLog", "print(", "getenv",
                      "CommandLine", "ProcessInfo", "Bundle", "#if", "addGlobalMonitor", "addLocalMonitor"] {
            XCTAssertFalse(source.contains(route), route)
        }
        // Cursor location only, frontier PID comparison only; no input monitoring.
        XCTAssertEqual(source.components(separatedBy: "NSEvent").count, 2) // mouseLocation only
        XCTAssertEqual(source.components(separatedBy: "NSWorkspace").count, 14) // PID comparisons + paired lifecycle notifications
        // Every trace is a fixed event; only two booleans are interpolated.
        XCTAssertEqual(source.components(separatedBy: "\\(").count, 3)
        for value in ["\\(shown, privacy: .public)", "\\(same, privacy: .public)"] {
            XCTAssertEqual(source.components(separatedBy: value).count, 2, value)
        }
        for (name, other) in production where name != menuBar {
            for route in ["NSStatus", "openWindow", "activate(", "setActivationPolicy", "deminiaturize", "orderFront", "makeKey", "Logger"] {
                XCTAssertFalse(other.contains(route), name + ": " + route)
            }
        }
    }

    /// One file may own an event tap. It listens to modifier changes only, never
    /// prompts, changes or posts anything. Only the readiness gate turns it on.
    func testOnlyTheGlobeFileListensAndItIsPassiveAndOptIn() throws {
        let production = try files("Sources/IRIS/ImageGuide")
        let source = try XCTUnwrap(production[globe])
        for single in ["CGEvent.tapCreate(", "tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,",
                       "eventsOfInterest: CGEventMask(1) << CGEventMask(CGEventType.flagsChanged.rawValue),", "CGEventMask(1)",
                       "return Unmanaged.passUnretained(event)", "CGPreflightListenEventAccess()", ".keyDown",
                       "counterForEventType(.combinedSessionState, eventType: .keyDown)", "Button("] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        for route in ["RequestListen", "PostEvent", ".post(", "tapPost", "setIntegerValueField", ".keyUp", "keyState(",
                      "UnicodeString", "cghidEventTap", "defaultTap", "AXIs", "NSEvent", "NSWorkspace", "ImageGuideLive",
                      "ImageGuideController", "ImageGuideCapture", "ImageGuideVoice", "ImageGuideWorker", "FileManager",
                      "FileHandle", "write(", "Pasteboard", "os_log", "NSLog", "print(", "getenv", "CommandLine",
                      "ProcessInfo", "Bundle", "URL", "#if", "while "] {
            XCTAssertFalse(source.contains(route), route)
        }
        for (name, other) in production where name != globe {
            XCTAssertEqual(other.components(separatedBy: "turnOn(").count - 1, name == background ? 1 : 0, name)
            for route in ["tapCreate", "ListenEventAccess", "CGEventSource"]
                where name != chrome || route != "CGEventSource" {
                XCTAssertFalse(other.contains(route), name + ": " + route)
            }
        }
    }

    func testBackgroundOnlyReadsReadinessAndStoresOneChoice() throws {
        let source = try XCTUnwrap(files("Sources/IRIS/ImageGuide")[background])
        for single in ["ImageGuideVoice.grants", "ImageGuideCapture.automaticPermitted", "globe.turnOn()",
                       "defaults.set(value, forKey: Self.preference)", "defaults.bool(forKey: Self.preference)",
                       "defaults.object(forKey: Self.preference)", "static let preference = \"IRIS.globeHoldEnabled\""] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        XCTAssertEqual(source.components(separatedBy: "defaults.").count, 4)
        let remainder = source.replacingOccurrences(of: "ImageGuideCapture.automaticPermitted", with: "")
        for route in ["ImageGuideCapture", "ImageGuidePill", "ImageGuideWorker", "ImageGuideReasoner", "ImageGuideLive",
                      "ImageGuideTyping", "NSWorkspace", "NSApp", "FileManager", "requestAccess", "requestAuthorization",
                      "Logger", "Task {", "Timer", "listen(", "capture(", "show?(", ".standard"] {
            XCTAssertFalse(remainder.contains(route), route)
        }
        let metadata = try Data(contentsOf: root.appendingPathComponent("Resources/IRIS-Background-Info.plist"))
        let fragment = try PropertyListSerialization.propertyList(from: metadata, format: nil)
        XCTAssertEqual(fragment as? [String: Bool], ["LSUIElement": true])
    }

    /// Two files may reach Accessibility, each for its own target. The other one has
    /// its own test below. This one checks TextEdit's Apple signature first,
    /// permits one bounded range reader, never prompts, walks children, reads titles or sends
    /// events, and has exactly one mutation, of one fixed literal.
    func testOnlyTheTextEditFileReachesAccessibilityAndItTypesOneFixedLiteral() throws {
        let production = try files("Sources/IRIS/ImageGuide")
        let source = try XCTUnwrap(production[textEdit])
        for single in ["AXUIElementSetAttributeValue(", "kAXSelectedTextAttribute as CFString, command.rawValue as CFString",
                       "AXUIElementCopyParameterizedAttributeValue(", "kAXStringForRangeParameterizedAttribute",
                       "(0...ImageGuideSemanticTyping.maximumUnits).contains(count)", "string.length == count",
                       "kAXSelectedTextRangesAttribute", "kAXSelectedTextRangeAttribute", "kAXFocusedAttribute",
                       "access.units(in: focus.element, count: after.count) == expected",
                       "AXUIElementCreateApplication(pid)", "SecCodeCheckValidity(",
                       // Consent is checked for TextEdit alone, and only on macOS 27.3 or later.
                       "guard #available(macOS 27.3, *) else { return false }",
                       "[Self.key(kAXTrustedCheckOptionTargetBundleIdentifier): profile.bundleIdentifier as CFString] as CFDictionary",
                       "return AXIsProcessTrustedWithOptions(options)", "kAXTrustedCheckOptionTargetBundleIdentifier",
                       "static let textEdit = Self(bundleIdentifier: \"com.apple.TextEdit\"", "AXIsProcessTrusted",
                       "anchor apple and identifier \\\"com.apple.TextEdit\\\"", "case greeting = \"Hello from IRIS\"",
                       "private static let spoken = [\"type\", \"hello\", \"from\", \"iris\"]",
                       "NSWorkspace.shared.frontmostApplication?.processIdentifier == pid",
                       "self.init(profiles: [.textEdit], access: ImageGuideTextEditLive())",
                       // One native profile. Another needs live evidence and a change here.
                       "Self(bundleIdentifier:", "name: \"TextEdit\", field: .documentTextArea)",
                       "scope == .caret || profile == .textEdit,",
                       "private final class ImageGuideTextEditLive", "app.activationPolicy == .regular",
                       "NSAccessibility.Attribute.containsProtectedContent", "owner == pid",
                       "self.binding = nil", "guard valid() else { return .refused(.stopped) }\n            guard now() < deadline",
                       "let command = ImageGuideTypeCommand.greeting", "guard access.insert(command, into: focus.element)"] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        XCTAssertEqual(source.components(separatedBy: "Hello from IRIS").count, 2)
        XCTAssertEqual(source.components(separatedBy: "access.insert(").count, 2)
        // No global check, which is also true when only some other app is allowed, no
        // all-apps target, no list of targets and no prompt.
        for route in ["AXIsProcessTrusted()", "kAXTrustedCheckTargetAllApplications", "kAXTrustedCheckOptionPrompt",
                      "CFArray", "AXUIElementCreateSystemWide",
                      "kAXChildrenAttribute", "kAXVisibleChildrenAttribute", "kAXContentsAttribute", "kAXRowsAttribute",
                      "kAXValueAttribute", "kAXTitleAttribute", "kAXDescriptionAttribute", "kAXHelpAttribute",
                      "kAXRTFForRange", "kAXAttributedString", "kAXWindowsAttribute", "kAXFocusedApplicationAttribute",
                      "kAXURLAttribute", "AXUIElementPerformAction", "AXUIElementCopyAttributeNames", "AXObserver",
                      "AXUIElementPostKeyboardEvent", "CGEvent", ".post(", "NSEvent", "Pasteboard", "NSAppleScript",
                      "Logger", "os_log", "NSLog", "print(", "UserDefaults", "FileManager", "Process(", "open(",
                      "activate(", "URL", "x-apple", "dlopen", "dlsym", "_AX", "while ", "#if", "Task", "async"] {
            XCTAssertFalse(source.contains(route), route)
        }
        // On HOLD until its source field can be told apart. See M11-SUPPORTED-APPS.md.
        for (name, other) in production { XCTAssertFalse(other.contains("ScriptEditor"), name) }
        for (name, other) in production where name != textEdit {
            for route in ["ImageGuideTextEditLive", "ImageGuideTargetProfile", "\"Hello from IRIS\""] {
                XCTAssertFalse(other.contains(route), name + ": " + route)
            }
            for route in ["AXUIElement", "AXIsProcess", "AXValue", "kAX", "SecCode", "SecRequirement"] where name != chrome {
                XCTAssertFalse(other.contains(route), name + ": " + route)
            }
        }
        // Each grammar reaches its own driver entry only from the final transcript.
        let pill = try XCTUnwrap(production["ImageGuidePillSession.swift"])
        for single in ["ImageGuideTypeCommand.matches(text)", "driver.insertLiteral(", "driver.bindTyping(",
                       "ImageGuideSemanticTyping()", "typing.insert(token, valid: valid)",
                       "ImageGuideChromeLiteral(text)", "driver.insertChromeLiteral(",
                       "typing.insert(token, literal: literal, valid: valid)"] {
            XCTAssertEqual(pill.components(separatedBy: single).count, 2, single)
        }
        XCTAssertFalse(pill.contains("insertLiteral(text"))
        XCTAssertFalse(pill.contains("matches(evidence"))
        XCTAssertFalse(pill.contains("matches(result"))
        for (name, other) in production where name != "ImageGuidePillSession.swift" && name != textEdit {
            for route in ["insertLiteral(", "bindTyping("] { XCTAssertFalse(other.contains(route), name + ": " + route) }
            for route in ["ImageGuideTypeCommand", "ImageGuideSemanticTyping"] where name != chrome {
                XCTAssertFalse(other.contains(route), name + ": " + route)
            }
        }
    }

    /// One bounded payload, one private source, one PID down/up pair. The Chrome
    /// AX adapter is read-only and the Globe listener remains passive.
    /// Keep the M11 test identifier. Its fixture policy now belongs to tests alone.
    func testTheChromeFileTypesOneFixedLiteralIntoItsOwnFixtureOnly() throws {
        let production = try files("Sources/IRIS/ImageGuide")
        let source = try XCTUnwrap(production[chrome])
        let fixture = try XCTUnwrap(files("Tests/IRISTests")["M11FixtureTyping.swift"])
        for required in ["access.checkFixture(bound.page, claim: true)", "ImageGuideChromeFixture",
                         "arguments.dropFirst().sorted() == expected.sorted() ? page : nil",
                         "access.units(spot.evidence) == Array(receipt.utf16)", "iris-m11-chromium."] {
            XCTAssertTrue(fixture.contains(required), required)
            XCTAssertFalse(source.contains(required), required)
        }
        for single in ["private struct ImageGuideNativeKeyboard", "CGPreflightPostEventAccess()",
                       "IsSecureEventInputEnabled()", "TISCopyCurrentKeyboardInputSource()", "kTISTypeKeyboardLayout",
                       "CGEventSource.flagsState(.hidSystemState)", "CGEventSource.flagsState(.combinedSessionState)",
                       "CGEventSource(stateID: .privateState)", "event.flags = []", "event.keyboardSetUnicodeString(",
                       "let units = literal.units", "static let maximumUnits = 512",
                       "(1...Self.maximumUnits).contains(units.count)", "event.keyboardGetUnicodeString(",
                       "guard count == units.count, encoded == units",
                       "CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)",
                       "CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)",
                       "down.postToPid(pid)\n            up.postToPid(pid)", "self.send = nil", "press.dispatchOnce()",
                       "keyboard.prepare(literal, for: bound.target.pid)", "self.bound = nil", "self.selected = nil",
                       "AXUIElementIsAttributeSettable(element, attribute as CFString,",
                       "settable(field, kAXSelectedTextAttribute)", "settable(field, kAXValueAttribute)",
                       "kAXSelectedTextRangesAttribute", "kAXSelectedTextRangeAttribute", "kAXEnabledAttribute",
                       "kAXWindowsAttribute", "kAXFrontmostAttribute", "AXUIElementCreateApplication(pid)",
                       "kAXIsEditableAttribute", "access.units(element) == units", "AXUIElementGetPid(app, &owner)",
                       "role == kAXTextFieldRole || role == kAXTextAreaRole", "case \"AXWebArea\":",
                       "before.range == bound.range, before.digest == bound.digest",
                       "guard try need(access.flag(element, .protected)) == false",
                       "static let bundleIdentifier = \"com.google.Chrome\"", "anchor apple generic and identifier",
                       "EQHXZ8M8AV", "access.copies() == 1",
                       "SecCodeCheckValidity(", "guard #available(macOS 27.3, *) else { return false }",
                       "return AXIsProcessTrustedWithOptions(options)", "AXIsProcessTrusted", "app.activationPolicy == .regular",
                       "NSWorkspace.shared.frontmostApplication?.processIdentifier == pid", "owner == expected",
                       "private final class ImageGuideChromeLive", "self.init(access: ImageGuideChromeLive(), keyboard: ImageGuideNativeKeyboard())",
                       "guard binding == .unsupported, scope == .caret else { return binding }"] {
            XCTAssertEqual(source.components(separatedBy: single).count, 2, single)
        }
        for (term, count) in [("URL", 0), (".postToPid(", 2), ("CGEvent(", 2), ("CGEventSource", 3),
                              ("open(", 0), ("openat(", 0), ("O_CREAT", 0), ("access.units(", 2),
                              ("KERN_PROCARGS2", 0), ("AXDOMIdentifier", 0), ("checkFixture", 0),
                              ("greeting.html", 0), ("iris-m11", 0), ("--user-data-dir", 0),
                              ("kAXChildrenAttribute", 0), ("AXUIElementCopyAttributeValues(", 0)] {
            XCTAssertEqual(source.components(separatedBy: term).count - 1, count, term)
        }
        for route in ["AXIsProcessTrusted()", "kAXTrustedCheckTargetAllApplications", "kAXTrustedCheckOptionPrompt",
                      "AXUIElementSetAttributeValue", "AXUIElementSetMultiple", "AXUIElementCopyParameterizedAttributeValue",
                      "AXUIElementCreateSystemWide", "kAXVisibleChildrenAttribute", "kAXContentsAttribute", "kAXTitleAttribute",
                      "kAXDescriptionAttribute", "kAXHelpAttribute", "kAXDocumentAttribute", "kAXAttributedString",
                      "AXEnhancedUserInterface", "AXManualAccessibility", "force-renderer-accessibility",
                      "AXUIElementPerformAction", "AXUIElementCopyAttributeNames", "AXUIElementCopyElementAtPosition",
                      "AXObserver", "AXUIElementPostKeyboardEvent", "CGRequest", "tapPost", "CGEventPost", ".post(",
                      "setIntegerValueField", "NSEvent", "mouseLocation", "Pasteboard", "NSAppleScript", "http",
                      "Logger", "os_log", "NSLog", "print(", "UserDefaults", "FileManager", "FileHandle", "Data(",
                      "write(", "unlink(", "Process(", "activate(", "terminate(", "dlopen", "dlsym", "RunLoop", "#if",
                      "Task", "async", "for.testing", "org.chromium"] {
            XCTAssertFalse(source.contains(route), route)
        }
        for (name, other) in production where name != chrome {
            // The sole exception is the window's injected consent closure. Keep
            // preflight, the keyboard and every other request out of these files.
            let consent = "read: ImageGuideAccessDiagnostic.current, request: { CGRequestPostEventAccess() }"
            XCTAssertEqual(other.components(separatedBy: consent).count - 1, name == "ImageGuideApp.swift" ? 1 : 0, name)
            let remainder = other.replacingOccurrences(of: consent, with: "")
            XCTAssertFalse(remainder.contains("CGRequest"), name)
            XCTAssertFalse(remainder.contains("PostEventAccess"), name)
            for route in ["com.google", "AXWebArea", "AXDOMIdentifier", "ImageGuideChromeFixture", "ImageGuideChromeLive",
                          "KERN_PROCARGS2", "ImageGuideNativeKeyboard", "keyboardEventSource:", "keyboardSetUnicodeString",
                          ".postToPid(", "CGEventPost", "tapPost", "AXUIElementPostKeyboardEvent"] {
                XCTAssertFalse(other.contains(route), name + ": " + route)
            }
        }
        let pill = try XCTUnwrap(production["ImageGuidePillSession.swift"])
        XCTAssertEqual(pill.components(separatedBy:
            "ImageGuideTypingTargets(textEdit: ImageGuideSemanticTyping(), chrome: ImageGuideChromeTyping())").count, 2)
    }

    func testChromeSelectsAtBindAndOnlyObservesAfterDispatch() throws {
        let source = try XCTUnwrap(files("Sources/IRIS/ImageGuide")[chrome])
        func ordered(_ fragments: [String]) throws {
            var tail = source[...]
            for fragment in fragments {
                let match = try XCTUnwrap(tail.range(of: fragment), fragment)
                tail = tail[match.upperBound...]
            }
        }
        try ordered(["self.bound = nil", "try keyboardReady()", "before = try recheck(", "before.digest == bound.digest",
                     "keyboard.prepare(", "try recheck(bound.target, until: limit, command: true) == before", "try permissions()", "try keyboardReady()", "guard valid(), now() < limit",
                     "guard press.dispatchOnce()", "return confirms(", "? .typed : .unconfirmed"])
        try ordered(["let binding = textEdit.bind(", "guard binding == .unsupported, scope == .caret",
                     "let page = chrome.bind(", "selected = (token, .chrome)", "selected.token == token",
                     "self.selected = nil", "switch selected.route", "case .textEdit:", "guard literal == nil", "return textEdit.insert(",
                     "case .chrome: return chrome.insert("])
        let observation = try XCTUnwrap(source.components(separatedBy: "private func confirms(").last?
            .components(separatedBy: "private func recheck(").first)
        XCTAssertTrue(observation.contains("if try sample()"))
        XCTAssertTrue(observation.contains("return try sample()"))
        for forbidden in ["dispatchOnce", "keyboard.prepare(", "prepareGreeting", "insert(", "postToPid", "claim: true"] {
            XCTAssertFalse(observation.contains(forbidden), forbidden)
        }
    }

    func testCompiledProductionSourcesHaveNoOtherCaptureNetworkOrUnrelatedDataRoute() throws {
        let production = try files("Sources/IRIS/ImageGuide")
        XCTAssertEqual(Set(production.keys), adapter.union([
            admission, "ImageGuideCard.swift", "ImageGuideController.swift", "ImageGuideHost.swift",
            "ImageGuidePNG.swift", reasoner, "ImageGuideSnapshot.swift", "ImageGuideWorker.swift"]))
        let allowed: Set<String> = ["AppKit", "Combine", "CoreGraphics", "Darwin", "Foundation", "ImageGuideCore",
                                    "ImageIO", "SwiftUI", "UniformTypeIdentifiers", "Vision", "zlib"]
        for (name, source) in production {
            for line in source.components(separatedBy: "\n")
            where line.hasPrefix("import ") || (line.hasPrefix("@") && line.contains(" import ")) {
                let module = try XCTUnwrap(line.components(separatedBy: "import ").last)
                XCTAssertTrue(allowed.contains(module) || (name == capture && module == "ScreenCaptureKit")
                                || (name == reasoner && module == "FoundationModels")
                                || (name == menuBar && module == "os")
                                || (name == textEdit && ["ApplicationServices", "CryptoKit", "Security"].contains(module))
                                || (name == chrome && ["ApplicationServices", "Carbon.HIToolbox", "CryptoKit", "Security"].contains(module))
                                || (name == voice && ["AVFoundation", "Speech"].contains(module)), name + ": " + module)
            }
            for route in ["ScreenCapture", "SCStream", "SCShareable", "CGWindowList", "CGDisplayStream", "CGDisplayCreateImage",
                          "AXUIElement", "AXIsProcess", "CGEventTap", "addGlobalMonitor", "URLSession", "NWConnection",
                          // No file may speak, the voice file included.
                          "AVSpeech", "NSSpeechSynth", ".speak(", "startSpeaking",
                          "AVCapture", "AVAudio", "SFSpeech", "sqlite3", "UserDefaults", "AppStorage", "SecItem",
                          "NSAppleScript", "NSWorkspace.shared.open", "Process(", "dlopen", "SMAppService"]
                // The framework names and types of five files. See their own tests above.
                where !(name == capture && ["ScreenCapture", "SCStream", "SCShareable", "CGWindowList"].contains(route))
                    && !(name == voice && ["AVCapture", "AVAudio", "SFSpeech"].contains(route))
                    && !(name == globe && route == "CGEventTap")
                    && !(name == background && route == "UserDefaults")
                    && !([textEdit, chrome].contains(name) && ["AXUIElement", "AXIsProcess"].contains(route)) {
                XCTAssertFalse(source.contains(route), name + ": " + route)
            }
        }
    }

    func testProductionAndSharedSourcesCarryNoSmokeRoute() throws {
        let production = try files("Sources/IRIS")
        XCTAssertNotNil(production["ImageGuideLive.swift"])
        for (name, source) in production {
            XCTAssertNil(source.range(of: "smoke", options: .caseInsensitive), name)
            XCTAssertFalse(source.contains(SyntheticSmokeFixture.digest), name)
        }
        let live = try XCTUnwrap(production["ImageGuideLive.swift"])
        for gate in ["sourcePID == 0 && (0...1).contains(age)", "NSApp.isActive && !NSApp.isHidden",
                     "window.isKeyWindow && NSApp.keyWindow === window", "ImageGuideInput.read(url, active: active)",
                     "[NSApplication.willResignActiveNotification]"] {
            XCTAssertTrue(live.contains(gate), gate)
        }
        // The panel response is the only production route into file admission.
        XCTAssertEqual(live.components(separatedBy: "ImageGuideInput.").count, 2)
        for (name, source) in production where name != "ImageGuideLive.swift" {
            XCTAssertFalse(source.contains("ImageGuideInput."), name)
        }
        let input = try XCTUnwrap(production[admission])
        XCTAssertEqual(input.components(separatedBy: " open(").count, 2)
        XCTAssertTrue(input.contains("O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY"))
        for route in ["openat", "fstatat", "O_DIRECTORY", "O_EVTONLY", "O_SHLOCK", "getfsstat", "xattr", "getpwuid",
                      "deletingLastPathComponent", "fileURLWithPath", "resolvingSymlinks", "contentsOf", "bookmark",
                      "startDownloading", "NSOpenPanel", "CommandLine", "ProcessInfo", "getenv", "FileHandle",
                      "Logger", "print(", "#if"] {
            XCTAssertFalse(input.contains(route), route)
        }
        for (name, source) in try files("Sources/IRIS/ImageGuide") where !adapter.contains(name) && name != admission {
            for route in ["NSOpenPanel", "URL", "ImageGuideInput", "ImageGuideLive", "permitsAction", "Data(contentsOf",
                          "FileManager", "FileHandle", "CommandLine", "ProcessInfo", "getenv", "#if"] {
                XCTAssertFalse(source.contains(route), name + ": " + route)
            }
        }
    }

    func testSmokeSourcesHaveNoInputPersistenceOrPrivilegedRoute() throws {
        let smoke = try files("Sources/IRISSyntheticSmoke")
        XCTAssertEqual(Set(smoke.keys), ["SyntheticSmokeApp.swift", "SyntheticSmokeFixture.swift", "SyntheticSmokeHost.swift"])
        for (name, source) in smoke {
            let imports = source.components(separatedBy: "\n").filter { $0.hasPrefix("import ") }
            XCTAssertTrue(Set(imports).isSubset(of: ["import AppKit", "import Combine", "import CryptoKit",
                                                     "import Foundation", "import ImageGuideCore", "import SwiftUI"]), name)
            for route in ["URL", "NSOpenPanel", "fileImporter", "onDrop", "FileManager", "FileHandle", "contentsOf", "Bundle",
                          "Pasteboard", "CommandLine", "ProcessInfo", "getenv", "UserDefaults", "AppStorage", "Process(",
                          "XPC", "CGEvent", "AXUIElement", "AXIsProcess", "ScreenCapture", "CGWindowList", "activate(",
                          "setActivationPolicy", "makeKey", "orderFront", "Logger", "print(", "#if", "dlopen",
                          "AVAudio", "AVCapture", "AVSpeech", "SFSpeech", "NSSpeech", "NSSound", "ImageGuideVoice("]
                // One fixed name in this app's own bundle, checked below.
                where name != "SyntheticSmokeFixture.swift" || !["URL", "Bundle"].contains(route) {
                XCTAssertFalse(source.contains(route), name + ": " + route)
            }
        }
        let fixture = try XCTUnwrap(smoke["SyntheticSmokeFixture.swift"])
        XCTAssertEqual(fixture.components(separatedBy: "Bundle").count, 2)
        XCTAssertTrue(fixture.contains("Bundle.main.resourceURL?.appendingPathComponent(name, isDirectory: false)"))
        XCTAssertEqual(fixture.components(separatedBy: "URL").count, 3) // resourceURL and the stored location
        XCTAssertEqual(fixture.components(separatedBy: "ImageGuideInput.read(location, active: active)").count, 2)
        for (name, source) in smoke where name != "SyntheticSmokeFixture.swift" {
            XCTAssertFalse(source.contains("SyntheticSmokeFixture("), name)
            XCTAssertFalse(source.contains("ImageGuideInput"), name)
        }
        let entry = try XCTUnwrap(smoke["SyntheticSmokeApp.swift"])
        XCTAssertEqual(entry.components(separatedBy: "Window(").count, 2)
        XCTAssertTrue(entry.contains("\"Load Synthetic Smoke Fixture\""))
    }
}
