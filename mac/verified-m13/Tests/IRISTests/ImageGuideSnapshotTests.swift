import CoreGraphics
import Foundation
import XCTest
import zlib
@testable import ImageGuideCore
@testable import IRIS

/// Generated in memory. No picker, window, screen or permission is involved.
private func drawing(width: Int, height: Int, alpha: CGImageAlphaInfo = .premultipliedLast) throws -> CGImage {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space, bitmapInfo: alpha.rawValue))
    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
    // Top left quarter red. The rest stays transparent. Origin is bottom left.
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: height - height / 2, width: width / 2, height: height / 2))
    return try XCTUnwrap(context.makeImage())
}

final class ImageGuideSnapshotPolicyTests: XCTestCase {
    private let own: Int32 = 100
    private let ownBundle = "com.example.own"

    private func admitted(_ change: (inout ImageGuideWindowFacts) -> Void = { _ in }) -> ImageGuideSnapshotSize? {
        var facts = ImageGuideWindowFacts(windowStyle: true, windows: 1, displays: 0, applications: 0,
                                          owner: 200, ownerBundle: "com.example.game",
                                          rect: CGRect(x: 10, y: 20, width: 800, height: 600), scale: 2)
        change(&facts)
        return facts.admitted(ownProcess: own, ownBundle: ownBundle)
    }

    func testOnlyOneWindowOfAnotherKnownProcessIsAdmitted() throws {
        let size = try XCTUnwrap(admitted())
        XCTAssertEqual(size.width, 1600)
        XCTAssertEqual(size.height, 1200)
        XCTAssertNotNil(admitted { $0.ownerBundle = nil }) // some games have no bundle identifier

        XCTAssertNil(admitted { $0.windowStyle = false })
        for count in [-1, 0, 2, Int.max] { XCTAssertNil(admitted { $0.windows = count }, "\(count)") }
        for count in [-1, 1, 2] {
            XCTAssertNil(admitted { $0.displays = count }, "\(count)")
            XCTAssertNil(admitted { $0.applications = count }, "\(count)")
        }
        for owner in [nil, -1, 0, own] as [Int32?] { XCTAssertNil(admitted { $0.owner = owner }) }
        XCTAssertNil(admitted { $0.ownerBundle = self.ownBundle })
        XCTAssertNil(admitted { $0.scale = 0 })
        XCTAssertNil(admitted { $0.rect = .null })
    }

    func testDimensionsAreFinitePositiveAndClampedWithTheirAspectRatio() throws {
        func size(_ width: CGFloat, _ height: CGFloat, _ scale: Double = 1) -> ImageGuideSnapshotSize? {
            ImageGuideSnapshotSize(rect: CGRect(origin: .zero, size: CGSize(width: width, height: height)), scale: scale)
        }
        let plain = try XCTUnwrap(size(1920, 1080))
        XCTAssertEqual([plain.width, plain.height], [1920, 1080]) // never scaled up or down needlessly

        for (width, height, scale) in [(1920, 1080, 2), (3840, 2160, 2), (20_000, 500, 1), (500, 20_000, 1)]
            as [(CGFloat, CGFloat, Double)] {
            let clamped = try XCTUnwrap(size(width, height, scale))
            XCTAssertLessThanOrEqual(clamped.width * clamped.height, ImageGuideSnapshotSize.pixelLimit)
            XCTAssertLessThanOrEqual(max(clamped.width, clamped.height), ImageGuideSnapshotSize.sideLimit)
            let wanted = Double(width / height), actual = Double(clamped.width) / Double(clamped.height)
            XCTAssertEqual(actual / wanted, 1, accuracy: 0.01)
        }

        for bad in [0, -1, .nan, .infinity] as [CGFloat] {
            XCTAssertNil(size(bad, 100))
            XCTAssertNil(size(100, bad))
        }
        for bad in [0, -1, .nan, .infinity] as [Double] { XCTAssertNil(size(100, 100, bad)) }
        XCTAssertNil(size(.greatestFiniteMagnitude, .greatestFiniteMagnitude, 2))
        XCTAssertNil(size(0.4, 0.4))
        XCTAssertNil(size(1_000_000, 1)) // no usable height remains
        XCTAssertNil(ImageGuideSnapshotSize(rect: CGRect(x: CGFloat.infinity, y: 0, width: 10, height: 10), scale: 1))

        XCTAssertTrue(plain.admits(width: 1920, height: 1080))
        XCTAssertTrue(plain.admits(width: 1, height: 1))
        for (width, height) in [(1921, 1080), (1920, 1081), (0, 1080), (1920, 0), (1080, 1920)] {
            XCTAssertFalse(plain.admits(width: width, height: height), "\(width)x\(height)")
        }
    }

    func testIncompressibleSnapshotsAlwaysFitTheEncodedLimit() {
        for (width, height) in [(2000, 2000), (2666, 1500), (488, 8192), (8192, 488)] {
            XCTAssertTrue(ImageGuideSnapshotSize.allowed(width: width, height: height))
            let worst = Int(compressBound(uLong(height * (1 + width * 3))))
            XCTAssertLessThanOrEqual(worst + 57, ImageGuidePNG.encodedLimit) // 57 bytes of PNG framing
        }
        XCTAssertFalse(ImageGuideSnapshotSize.allowed(width: 2001, height: 2000))
        XCTAssertFalse(ImageGuideSnapshotSize.allowed(width: 8193, height: 1))
    }

    func testGateAcceptsOneReplyPerRequest() {
        var gate = ImageGuideWindowGate()
        let first = UUID(), second = UUID()
        XCTAssertEqual(gate.answer(first, streamless: true), .ignored) // nothing was asked
        XCTAssertFalse(gate.shoot(first))
        XCTAssertTrue(gate.begin(first))
        XCTAssertFalse(gate.begin(second))
        XCTAssertFalse(gate.shoot(first)) // no reply yet
        XCTAssertEqual(gate.answer(second, streamless: true), .ignored)
        XCTAssertEqual(gate.answer(first, streamless: true), .accepted)
        XCTAssertEqual(gate.answer(first, streamless: true), .ignored) // duplicate
        XCTAssertFalse(gate.shoot(second))
        XCTAssertTrue(gate.shoot(first))
        XCTAssertFalse(gate.shoot(first)) // one snapshot
        XCTAssertEqual(gate.answer(first, streamless: true), .ignored)
        gate.finish(first)
        XCTAssertTrue(gate.begin(second))
        XCTAssertEqual(gate.answer(first, streamless: true), .ignored) // stale
        XCTAssertEqual(gate.answer(second, streamless: true), .accepted)
        gate.finish(second) // the user cancelled in the picker
        XCTAssertFalse(gate.isLocked)
        XCTAssertTrue(gate.begin(UUID()))
    }

    func testUnansweredOrForeignRequestLocksForGood() {
        for foreign in [false, true] {
            var gate = ImageGuideWindowGate()
            let request = UUID()
            XCTAssertTrue(gate.begin(request))
            XCTAssertFalse(gate.abandon(UUID()))
            XCTAssertFalse(gate.isLocked)
            if foreign {
                XCTAssertEqual(gate.answer(request, streamless: false), .foreign)
            } else {
                XCTAssertTrue(gate.abandon(request))
            }
            XCTAssertTrue(gate.isLocked)
            XCTAssertEqual(gate.answer(request, streamless: true), .ignored)
            XCTAssertFalse(gate.shoot(request))
            gate.finish(request)
            XCTAssertFalse(gate.abandon(request))
            XCTAssertFalse(gate.begin(UUID()))
            XCTAssertTrue(gate.isLocked)
        }
    }

    func testAbandonedSnapshotStaysBusyUntilItReturns() {
        var gate = ImageGuideWindowGate()
        let answered = UUID(), shooting = UUID()
        XCTAssertTrue(gate.begin(answered))
        XCTAssertEqual(gate.answer(answered, streamless: true), .accepted)
        XCTAssertTrue(gate.abandon(answered)) // acknowledged, so nothing can arrive late
        XCTAssertFalse(gate.isLocked)

        XCTAssertTrue(gate.begin(shooting))
        XCTAssertEqual(gate.answer(shooting, streamless: true), .accepted)
        XCTAssertTrue(gate.shoot(shooting))
        XCTAssertFalse(gate.abandon(shooting)) // picker state must not be restored yet
        XCTAssertTrue(gate.isShooting)
        XCTAssertFalse(gate.begin(UUID()))
        gate.finish(shooting)
        XCTAssertFalse(gate.isShooting)
        XCTAssertTrue(gate.begin(UUID()))
    }

    func testEncodedSnapshotPassesTheStrictDecoderUprightAndOpaque() throws {
        for (width, height) in [(64, 32), (1600, 901)] {
            let bytes = try ImageGuideSnapshot.encode(drawing(width: width, height: height), active: { true }).get()
            let raster = try XCTUnwrap(ImageGuidePNG.decode(bytes) { true })
            XCTAssertEqual([raster.width, raster.height], [width, height])
            XCTAssertEqual(raster.alphaInfo, .noneSkipLast)
            let pixels = try XCTUnwrap(raster.dataProvider?.data)
            let base = try XCTUnwrap(CFDataGetBytePtr(pixels))
            func pixel(_ x: Int, _ y: Int) -> [UInt8] {
                Array(UnsafeBufferPointer(start: base + y * raster.bytesPerRow + x * 4, count: 3))
            }
            XCTAssertEqual(pixel(2, 2), [255, 0, 0])
            XCTAssertEqual(pixel(width - 2, 2), [255, 255, 255])
            XCTAssertEqual(pixel(2, height - 2), [255, 255, 255])
        }
    }

    func testEncoderRefusesOversizeAndStopsAtEveryCheckpoint() throws {
        let large = try drawing(width: 4001, height: 1000)
        XCTAssertEqual(ImageGuideSnapshot.encode(large, active: { true }), .failure(.image))
        let image = try drawing(width: 8, height: 8)
        var checkpoints = 0
        _ = ImageGuideSnapshot.encode(image) { checkpoints += 1; return true }
        XCTAssertEqual(checkpoints, 4)
        for stop in 0..<checkpoints {
            var calls = 0
            let result = ImageGuideSnapshot.encode(image) {
                defer { calls += 1 }
                return calls < stop
            }
            XCTAssertEqual(result, .failure(.stopped), "checkpoint \(stop)")
        }
    }

    func testHandoffRelaxesFocusAndViewOnly() {
        let scope = ImageGuideScope(owned: true, active: false, visible: false, consoleUsable: true,
                                    unrelatedSheet: false, foreignKey: true)
        XCTAssertFalse(scope.safe)
        XCTAssertTrue(scope.survivesHandoff)
        // Confirm still needs the full scope and a physical event.
        XCTAssertFalse(scope.permitsAction(parentKey: true, sameWindow: true, direct: true, sourcePID: 0, age: 0))
        let losses: [(inout ImageGuideScope) -> Void] = [
            { $0.owned = false }, { $0.consoleUsable = false }, { $0.unrelatedSheet = true }
        ]
        for change in losses {
            var lost = scope
            change(&lost)
            XCTAssertFalse(lost.survivesHandoff)
        }
    }
}

/// The Fn path's window choice, from synthetic metadata only. No window list,
/// capture list, screen or permission is involved.
final class ImageGuideActiveWindowTests: XCTestCase {
    private let own: Int32 = 100, app: Int32 = 200, other: Int32 = 300
    private let full = CGRect(x: 0, y: 0, width: 800, height: 600)

    private func listed(_ id: UInt32, _ owner: Int32, _ bounds: CGRect? = nil, layer: Int = 0,
                        alpha: Double = 1, onScreen: Bool = true) -> ImageGuideListedWindow {
        ImageGuideListedWindow(id: id, owner: owner, layer: layer, alpha: alpha, bounds: bounds ?? full, onScreen: onScreen)
    }

    private func shared(_ windows: [ImageGuideListedWindow]) -> [ImageGuideShareableWindow] {
        windows.map { ImageGuideShareableWindow(id: $0.id, owner: $0.owner, layer: $0.layer, onScreen: $0.onScreen) }
    }

    /// By default the capture list agrees with the ordered list, in reverse
    /// order, because its order means nothing.
    private func choose(_ ordered: [ImageGuideListedWindow]?, owner: Int32? = nil,
                        shareable: [ImageGuideShareableWindow]? = nil) -> UInt32? {
        ImageGuideActiveWindow.choose(owner: owner ?? app, ownProcess: own, ordered: ordered,
                                      shareable: shareable ?? shared((ordered ?? []).reversed()))
    }

    func testFrontmostOfSeveralSameProcessWindowsIsChosenByOrderAlone() {
        let small = CGRect(x: 100, y: 100, width: 200, height: 150)
        XCTAssertEqual(choose([listed(11, app), listed(12, app), listed(13, app)]), 11)
        XCTAssertEqual(choose([listed(13, app), listed(12, app), listed(11, app)]), 13)
        // Overlapping: the smaller, higher-numbered window in front still wins.
        XCTAssertEqual(choose([listed(90, app, small), listed(5, app, full)]), 90)
        XCTAssertEqual(choose([listed(5, app, full), listed(90, app, small)]), 5)
        // Capture list order never matters.
        let ordered = [listed(21, app), listed(22, app)]
        XCTAssertEqual(choose(ordered, shareable: shared(ordered)), 21)
        XCTAssertEqual(choose(ordered, shareable: shared(ordered.reversed())), 21)
    }

    func testOtherLayersAndUndrawnWindowsAreSkippedNeverChosen() {
        let ordered = [
            listed(1, other, layer: 25),          // menu bar of another process
            listed(2, own, layer: 3),             // IRIS's own floating pill
            listed(3, app, layer: 3),             // the app's floating palette
            listed(4, app, layer: -20),           // below normal windows
            listed(5, app, alpha: 0),             // transparent
            listed(6, app, CGRect(x: 0, y: 0, width: 0, height: 600)),
            listed(7, app, CGRect(x: 0, y: 0, width: 800, height: -1)),
            listed(8, app, CGRect(x: CGFloat.nan, y: 0, width: 800, height: 600)),
            listed(9, app, onScreen: false),
            listed(10, other, alpha: 0),          // invisible overlay of another process
            listed(11, app),
            listed(12, app)
        ]
        XCTAssertEqual(choose(ordered), 11)
        // Nothing normal and drawn of the app: refuse, never another layer.
        XCTAssertNil(choose(Array(ordered.prefix(10))))
        XCTAssertNil(choose([listed(3, app, layer: 3), listed(31, other)]))
    }

    func testAnotherProcessWindowInFrontRefusesOnlyWhenItOverlaps() {
        let left = CGRect(x: 0, y: 0, width: 400, height: 600)
        let right = CGRect(x: 400, y: 0, width: 400, height: 600)   // touches, no shared area
        let inside = CGRect(x: 350, y: 10, width: 100, height: 100)
        // No silent fallback to the app's window behind a covering window.
        XCTAssertNil(choose([listed(1, other, inside), listed(2, app, left), listed(3, app, right)]))
        XCTAssertNil(choose([listed(1, own, inside), listed(2, app, left)])) // IRIS's own normal window
        XCTAssertEqual(choose([listed(1, other, right), listed(2, app, left)]), 2)
        XCTAssertEqual(choose([listed(1, other, CGRect(x: 2000, y: 0, width: 300, height: 300)), listed(2, app)]), 2)
        // Behind the chosen window, anything else is irrelevant.
        XCTAssertEqual(choose([listed(2, app, left), listed(1, other, inside)]), 2)
        // The foreground app has no normal window at all.
        XCTAssertNil(choose([listed(1, other), listed(2, other, inside)]))
    }

    func testChosenWindowMustAppearOnceInTheCaptureListWithTheSameOwnerAndLayer() {
        let ordered = [listed(11, app), listed(12, app)]
        func capture(_ change: (inout ImageGuideShareableWindow) -> Void) -> UInt32? {
            var list = shared(ordered)
            change(&list[0])
            return choose(ordered, shareable: list)
        }
        XCTAssertEqual(capture { _ in }, 11)
        // Each conflict refuses. Window 12 is never taken in its place.
        XCTAssertNil(capture { $0.id = 99 })
        XCTAssertNil(capture { $0.owner = nil })
        XCTAssertNil(capture { $0.owner = self.other })
        XCTAssertNil(capture { $0.owner = self.own })
        XCTAssertNil(capture { $0.layer = 1 })
        XCTAssertNil(capture { $0.onScreen = false })
        XCTAssertNil(choose(ordered, shareable: shared([listed(12, app)])))
        XCTAssertNil(choose(ordered, shareable: shared(ordered + [listed(11, app)]))) // duplicated number
        XCTAssertNil(choose(ordered, shareable: []))
    }

    func testInvalidOwnerOrUnknownMetadataRefuses() {
        let ordered = [listed(11, app)]
        for owner in [0, -1, own, other] as [Int32] { XCTAssertNil(choose(ordered, owner: owner), "\(owner)") }
        XCTAssertNil(choose([listed(11, own)], owner: own))
        XCTAssertNil(choose(nil, shareable: shared(ordered)))
        XCTAssertNil(choose([]))
    }

    private func entry(_ id: Any, owner: Any = 200, layer: Any = 0, alpha: Any = 1.0,
                       bounds: Any? = CGRect(x: 1, y: 2, width: 30, height: 40).dictionaryRepresentation,
                       onScreen: Any? = nil) -> [String: Any] {
        var entry: [String: Any] = [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: owner,
                                    kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha]
        if let bounds { entry[kCGWindowBounds as String] = bounds }
        if let onScreen { entry[kCGWindowIsOnscreen as String] = onScreen }
        return entry
    }

    func testMetadataListReadsOnlyWellFormedEntriesAndRefusesTheWholeListOtherwise() throws {
        let parsed = try XCTUnwrap(ImageGuideListedWindow.list([
            entry(7), entry(8, layer: 3, alpha: 0.5, onScreen: true), entry(9, onScreen: false)
        ]))
        XCTAssertEqual(parsed, [
            listed(7, app, CGRect(x: 1, y: 2, width: 30, height: 40)),
            listed(8, app, CGRect(x: 1, y: 2, width: 30, height: 40), layer: 3, alpha: 0.5),
            listed(9, app, CGRect(x: 1, y: 2, width: 30, height: 40), onScreen: false)
        ])
        XCTAssertEqual(ImageGuideListedWindow.list([]), [])
        XCTAssertEqual(ImageGuideListedWindow.list([entry(7, onScreen: "yes")])?.first?.onScreen, false)

        var missing = entry(7)
        missing[kCGWindowOwnerPID as String] = nil
        let malformed: [[String: Any]] = [
            missing, entry("7"), entry(0), entry(-1), entry(Int(UInt32.max) + 1),
            entry(7, owner: "200"), entry(7, owner: Int(Int32.max) + 1),
            entry(7, layer: "0"), entry(7, alpha: "1"),
            entry(7, bounds: nil), entry(7, bounds: "0,0,10,10"), entry(7, bounds: [String: Int]())
        ]
        for bad in malformed {
            XCTAssertNil(ImageGuideListedWindow.list([entry(5), bad]), "\(bad.keys.sorted())")
        }
        XCTAssertNil(ImageGuideListedWindow.list([entry(5), entry(6), entry(5)])) // repeated number
    }

    func testParsedListFeedsTheSameChoice() throws {
        let front = CGRect(x: 0, y: 0, width: 500, height: 400)
        let ordered = try XCTUnwrap(ImageGuideListedWindow.list([
            entry(40, owner: 300, layer: 25, bounds: front.dictionaryRepresentation),
            entry(41, owner: 200, layer: 3, bounds: front.dictionaryRepresentation),
            entry(42, owner: 200, bounds: front.dictionaryRepresentation),
            entry(43, owner: 200, bounds: front.dictionaryRepresentation)
        ]))
        XCTAssertEqual(choose(ordered), 42)
        XCTAssertNil(choose(ordered, shareable: shared(ordered.filter { $0.id != 42 })))
    }
}

/// Both inputs through the real controller, worker and decoder. The picker is a
/// closure, the snapshot is generated, and the reader is scripted.
@MainActor private final class SnapshotFake: ImageGuideEnvironment {
    var now = ContinuousClock.now
    var isSafe = true
    var image: CGImage?
    var sources: [ImageGuideSource] = []
    var pending: (@MainActor (Selection) -> Void)?
    var snapshots = 0
    var reads: [(image: CGImage, finish: @MainActor (ImageGuideEvidence?) -> Void)] = []
    private var bytes: (@Sendable (() -> Bool) -> Result<Data, ImageGuideRefusal>)?
    private let worker = ImageGuideWorker()

    func authorizeAction(_ session: UUID) -> Bool { isSafe }
    func safe(_ session: UUID) -> Bool { isSafe }
    func choose(_ session: UUID, finish: @escaping @MainActor (Selection) -> Void) {
        sources.append(.file)
        pending = finish
        bytes = { _ in .success(ImageGuideFixture.png()) }
    }
    func capture(_ session: UUID, finish: @escaping @MainActor (Selection) -> Void) {
        sources.append(.window)
        pending = finish
        let image = self.image
        bytes = { active in
            guard let image else { return .failure(.unreadable) }
            return ImageGuideSnapshot.encode(image, active: active)
        }
    }
    func validate(_ selected: ImageGuideSelection, session: UUID, until: Instant,
                  finish: @escaping @MainActor (Result<CGImage, ImageGuideRefusal>) -> Void) -> Bool {
        guard let bytes else { return false }
        self.bytes = nil
        if sources.last == .window { snapshots += 1 }
        return worker.decode(session: session, until: until, source: { bytes($0) }, finish: finish)
    }
    func recognize(_ image: CGImage, session: UUID, until: Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool {
        reads.append((image, finish))
        return true
    }
    func cancel(_ session: UUID) { worker.cancel(session) }
    func dismiss(_ session: UUID) {}
}

@MainActor final class ImageGuideSnapshotFlowTests: XCTestCase {
    private let fake = SnapshotFake()
    private lazy var guide = ImageGuideController(environment: fake)
    private let evidence = ImageGuideEvidence.reduce(count: 1) { _ in ("Quarterly Summary", 0.98) }

    private func select() async throws {
        fake.pending?(.success(ImageGuideSelection()))
        let limit = ContinuousClock.now + .seconds(10)
        while guide.phase == .validating, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testBothSourcesShareOneReadLookupAndClearButOnlyASnapshotWaitsForConfirm() async throws {
        fake.image = try drawing(width: 40, height: 20)
        for (index, source) in [ImageGuideSource.file, .window].enumerated() {
            guide.choose(source)
            XCTAssertEqual(guide.source, source)
            XCTAssertEqual(guide.phase, .choosing)
            XCTAssertEqual(fake.snapshots, 0) // nothing is taken before the picker reply
            try await select()
            XCTAssertEqual(guide.phase, source == .file ? .reading : .preview)
            XCTAssertEqual(guide.source, source)
            // The file is already being read. The snapshot is not read before Confirm.
            XCTAssertEqual(fake.reads.count, 1)
            let ticket = try XCTUnwrap(guide.ticket), shown = try XCTUnwrap(guide.image)
            XCTAssertEqual(shown.width, source == .file ? 2 : 40)

            guide.confirm(ticket)
            guide.confirm(ticket)
            XCTAssertEqual(fake.reads.count, index + 1)
            XCTAssertTrue(fake.reads.last?.image === shown)
            fake.reads.last?.finish(evidence)
            guide.edit("Quarterly Summary", for: ticket)
            guide.ask(ticket)
            XCTAssertEqual(guide.answer, .match("Quarterly Summary"))
            guide.edit("open Quarterly Summary", for: ticket)
            guide.ask(ticket)
            XCTAssertNil(guide.answer)
            XCTAssertEqual(guide.grounding, .settled(.abstain))

            guide.listen(ticket) // this adapter has no voice
            XCTAssertEqual(guide.hearing, .refused(.unavailable))

            guide.clear()
            XCTAssertEqual(guide.phase, .empty)
            XCTAssertNil(guide.source)
            XCTAssertNil(guide.image)
            XCTAssertNil(guide.ticket)
        }
        XCTAssertEqual(fake.sources, [.file, .window])
        XCTAssertEqual(fake.snapshots, 1)
    }

    func testDuplicateStaleAndLateRepliesTakeNothing() async throws {
        fake.image = try drawing(width: 40, height: 20)
        guide.choose(.window)
        guide.choose(.window) // already asking
        guide.choose()
        XCTAssertEqual(fake.sources, [.window])
        let old = fake.pending
        guide.clear()
        old?(.success(ImageGuideSelection()))
        XCTAssertEqual(guide.phase, .empty)
        XCTAssertEqual(fake.snapshots, 0)

        guide.choose(.window)
        old?(.failure(.cancelled))
        XCTAssertEqual(guide.phase, .choosing)
        fake.now = fake.now.advanced(by: .seconds(90))
        fake.pending?(.success(ImageGuideSelection()))
        XCTAssertEqual(guide.phase, .stopped(.timedOut))
        XCTAssertEqual(fake.snapshots, 0)

        guide.choose(.window)
        try await select()
        try await select() // duplicate
        XCTAssertEqual(fake.snapshots, 1)
        let ticket = try XCTUnwrap(guide.ticket)
        fake.now = fake.now.advanced(by: .seconds(60))
        guide.confirm(ticket)
        XCTAssertEqual(guide.phase, .stopped(.timedOut))
        XCTAssertNil(guide.image)
        XCTAssertTrue(fake.reads.isEmpty)
    }

    func testRefusalsKeepNoImageAndNeverUseFileWording() async throws {
        for cause in [ImageGuideController.Cause.cancelled, .windowRefused, .captureFailed, .captureLocked, .workerUnavailable] {
            guide.choose(.window)
            fake.pending?(.failure(cause))
            XCTAssertEqual(guide.phase, .stopped(cause))
            XCTAssertNil(guide.source)
            XCTAssertNil(guide.image)
        }
        XCTAssertEqual(fake.snapshots, 0)
        fake.image = nil // the snapshot call returned an error
        guide.choose(.window)
        try await select()
        XCTAssertEqual(guide.phase, .stopped(.captureFailed))
        XCTAssertNil(guide.refusal)
        XCTAssertNil(guide.ticket)
        XCTAssertTrue(fake.reads.isEmpty)
    }

    func testSafetyLossDiscardsTheSnapshot() async throws {
        fake.image = try drawing(width: 40, height: 20)
        guide.choose(.window)
        fake.isSafe = false
        fake.pending?(.success(ImageGuideSelection()))
        XCTAssertEqual(guide.phase, .stopped(.foregroundUnsafe))
        XCTAssertEqual(fake.snapshots, 0)
        fake.isSafe = true
        guide.choose(.window)
        try await select()
        let ticket = try XCTUnwrap(guide.ticket)
        fake.isSafe = false
        guide.confirm(ticket)
        XCTAssertEqual(guide.phase, .stopped(.foregroundUnsafe))
        XCTAssertNil(guide.image)
        XCTAssertTrue(fake.reads.isEmpty)
    }

    func testProductionAdapterExpectsNoHandoffWithoutACapture() {
        XCTAssertFalse(ImageGuideLive().expectsHandoff)
    }
}
