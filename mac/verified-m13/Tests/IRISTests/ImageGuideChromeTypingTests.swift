import AppKit
import XCTest
@testable import IRIS
@testable import ImageGuideCore

/// Plain AX identities and a virtual clock. No launch arguments, DOM ID,
/// URL, receipt, browser, system preflight or native event are available.
@MainActor private final class Page: ImageGuideChromeAccess, ImageGuideKeyboard {
    let pid = getpid() + 1
    let bounds = CGRect(x: 40, y: 80, width: 900, height: 600)
    let app = NSObject(), group = NSObject(), outer = NSObject()
    var process = NSObject(), window = NSObject(), web = NSObject(), field = NSObject()
    var front = true, signed = true, allowed = true, posting = true, regular = true
    var bundle = "com.google.Chrome", count = 1, windows = 1
    var inPage = true, nested = false, focused = true, main = true, wrongHost = false, moved = false
    var role = "AXTextField", subrole: String?
    var protection: ImageGuideChromeReply<Bool> = .value(false)
    var editable: ImageGuideChromeReply<Bool> = .value(true)
    var editabilityFlag: ImageGuideChromeReply<Bool> = .missing
    var enabled: ImageGuideChromeReply<Bool> = .value(true)
    var settable = true, secure = false, layout = true, held = false
    var value = Array("abc".utf16), range = NSRange(location: 1, length: 0)
    var ranges: ImageGuideChromeReply<[NSRange]> = .missing
    var cold = false, failed = false, unreadable = false, creates = true
    var time = ContinuousClock.now
    var appReads = 0, valueReads = 0, preparations = 0
    var pauses: [TimeInterval] = [], payloads: [[UInt16]] = [], recipients: [pid_t] = []
    var onPrepare: ((Page) -> Void)?, onRead: ((Page) -> Void)?, onPause: ((Page) -> Void)?
    var onDispatch: ((Page) -> Void)? = { $0.apply() }

    func resolver() -> ImageGuideChromeTyping {
        ImageGuideChromeTyping(access: self, keyboard: self, now: { self.time })
    }

    func foreground(_ pid: pid_t) -> (bundleIdentifier: String, regular: Bool, instance: NSObject)? {
        front && pid == self.pid ? (bundle, regular, process) : nil
    }
    func copies() -> Int { count }
    func signed(_ pid: pid_t) -> Bool { signed && pid == self.pid }
    func trusted() -> Bool { allowed }
    func application(_ pid: pid_t) -> AnyObject? { appReads += 1; return pid == self.pid ? app : nil }
    func wake(_ app: AnyObject) { cold = false }
    func same(_ a: AnyObject, _ b: AnyObject) -> Bool { a === b }
    func link(_ source: AnyObject, _ link: ImageGuideChromeLink) -> ImageGuideChromeReply<AnyObject> {
        switch link {
        case .focusedWindow: return .value(window)
        case .focusedElement: return failed ? .failed : cold ? .missing : .value(field)
        case .window: return .value(wrongHost ? outer : window)
        case .parent:
            if source === field { return .value(group) }
            if source === group { return .value(inPage ? web : window) }
            if source === web { return .value(nested ? outer : window) }
            return source === outer ? .value(window) : .failed
        }
    }
    func text(_ source: AnyObject, _ text: ImageGuideChromeText) -> ImageGuideChromeReply<String> {
        if text == .subrole {
            if source === window { return .value("AXStandardWindow") }
            if let subrole { return .value(subrole) }
            return .missing
        }
        if source === window { return .value("AXWindow") }
        if source === web || source === outer { return .value("AXWebArea") }
        if source === group { return .value("AXGroup") }
        return source === field ? .value(role) : .failed
    }
    func flag(_ source: AnyObject, _ flag: ImageGuideChromeFlag) -> ImageGuideChromeReply<Bool> {
        switch flag {
        case .main: return .value(main)
        case .frontmost: return .value(front)
        case .focused: return .value(focused)
        case .protected: return source === field ? protection : .missing
        }
    }
    func frame(_ window: AnyObject) -> ImageGuideChromeReply<CGRect> { .value(moved ? .zero : bounds) }
    func characters(_ field: AnyObject) -> ImageGuideChromeReply<Int> { .value(value.count) }
    func selection(_ field: AnyObject) -> ImageGuideChromeReply<NSRange> { .value(range) }
    func selectionRanges(_ field: AnyObject) -> ImageGuideChromeReply<[NSRange]> { ranges }
    func selectedTextSettable(_ field: AnyObject) -> ImageGuideChromeReply<Bool> { .value(settable) }
    func enabled(_ field: AnyObject) -> ImageGuideChromeReply<Bool> { enabled }
    func editable(_ field: AnyObject) -> ImageGuideChromeReply<Bool> { editabilityFlag }
    func valueSettable(_ field: AnyObject) -> ImageGuideChromeReply<Bool> { editable }
    func windowCount(_ app: AnyObject) -> ImageGuideChromeReply<Int> { .value(windows) }
    func units(_ element: AnyObject) -> [UInt16]? {
        XCTAssertTrue(element === field)
        XCTAssertNil(subrole)
        guard case .value(false) = protection, !secure else { XCTFail("unsafe read"); return nil }
        valueReads += 1
        let snapshot = value
        onRead?(self)
        return unreadable ? nil : snapshot
    }
    func pause(_ seconds: TimeInterval) { time += .seconds(seconds); pauses.append(seconds); onPause?(self) }
    func mayPost() -> Bool { posting }
    func secureInput() -> Bool { secure }
    func plainLayout() -> Bool { layout }
    func modifiersDown() -> Bool { held }
    func prepare(_ literal: ImageGuideChromeLiteral, for pid: pid_t) -> ImageGuidePreparedPress? {
        preparations += 1
        onPrepare?(self)
        guard creates else { return nil }
        return ImageGuidePreparedPress { [self] in
            recipients.append(pid)
            payloads.append(literal.units)
            onDispatch?(self)
        }
    }
    func apply() {
        guard let payload = payloads.last else { return XCTFail("no post") }
        value.replaceSubrange(range.location..<NSMaxRange(range), with: payload)
        range = NSRange(location: range.location + payload.count, length: 0)
    }
}

@MainActor final class ImageGuideChromeTypingTests: XCTestCase {
    private func bind(_ page: Page, _ typing: ImageGuideChromeTyping) throws -> ImageGuideTypeToken {
        let result = typing.bind(owner: page.pid, window: page.bounds)
        guard case .bound(let token) = result else {
            XCTFail("Unexpected binding \(result)")
            throw ImageGuideTypeRefusal.context
        }
        return token
    }

    func testOnlyAnAnchoredVerbAndBoundedSingleLineLiteral() throws {
        for text in ["  Hi, IRIS! ", "e\u{301} 🧑🏽‍💻", "你好。", "press Return", String(repeating: "🙂", count: 10)] {
            XCTAssertEqual(try XCTUnwrap(ImageGuideChromeLiteral("tYPe " + text)).units, Array(text.utf16))
        }
        for words in ["", "Type", "Type ", "Type    ", " Type hi", "typewriter", "Type, hi", "Ｔype hi",
                      "please type x", "Type\tx", "Type x\n", "Type x\r", "Type x\u{2028}", "Type x\u{0}",
                      "Type x\u{7f}", "Type x\u{F700}", "Type x\u{202E}", "Type " + String(repeating: "a", count: 513),
                      "Type " + String(repeating: "🙂", count: 257)] {
            XCTAssertNil(ImageGuideChromeLiteral(words), words)
        }
    }

    func testEmptyMiddleEndAndExactSelectionOnBothOrdinaryRoles() throws {
        for role in ["AXTextField", "AXTextArea"] {
            for (left, selection, right) in [("", "", ""), ("", "", "右"), ("A🙂", "", "e\u{301}Z"),
                                             ("🇸🇬", "e\u{301}🐝", "。"), ("ABC", "", ""), ("", "ab", "")] {
                let page = Page(), typing = page.resolver()
                page.role = role
                page.value = Array((left + selection + right).utf16)
                page.range = NSRange(location: left.utf16.count, length: selection.utf16.count)
                let token = try bind(page, typing)
                let payload = "Hi, 👩‍💻é!"
                let command = try XCTUnwrap(ImageGuideChromeLiteral("Type " + payload))
                XCTAssertEqual(typing.insert(token, literal: command, valid: { true }), .typed)
                XCTAssertEqual(page.value, Array((left + payload + right).utf16))
                XCTAssertEqual(page.range, NSRange(location: (left + payload).utf16.count, length: 0))
                XCTAssertEqual(page.payloads, [Array(payload.utf16)])
                XCTAssertEqual(page.recipients, [page.pid])
                XCTAssertEqual(typing.insert(token, literal: command, valid: { true }), .refused(.stopped))
                XCTAssertEqual(page.preparations, 1)
            }
        }
    }

    func testSecureReadOnlyUnknownAddressBarAndAmbiguityNeverReadValues() {
        let changes: [(Page) -> Void] = [
            { $0.subrole = "AXSecureTextField" }, { $0.subrole = "AXSearchField" }, { $0.secure = true },
            { $0.protection = .value(true) }, { $0.protection = .missing }, { $0.protection = .failed },
            { $0.editable = .value(false) }, { $0.editable = .missing }, { $0.settable = false },
            { $0.editabilityFlag = .value(false) }, { $0.editabilityFlag = .failed },
            { $0.enabled = .value(false) }, { $0.enabled = .failed }, { $0.role = "AXComboBox" },
            { $0.inPage = false }, { $0.nested = true }, { $0.wrongHost = true }, { $0.moved = true },
            { $0.windows = 2 }, { $0.focused = false }, { $0.main = false }, { $0.failed = true },
            { $0.ranges = .value([$0.range, $0.range]) }, { $0.ranges = .value([NSRange(location: 0, length: 1)]) },
            { $0.ranges = .failed }, { $0.layout = false }, { $0.value = Array(repeating: 97, count: 65_537) }
        ]
        for (index, change) in changes.enumerated() {
            let page = Page()
            change(page)
            if case .bound = page.resolver().bind(owner: page.pid, window: page.bounds) { XCTFail("bound \(index)") }
            XCTAssertEqual(page.valueReads, 0, "case \(index)")
            XCTAssertTrue(page.payloads.isEmpty)
        }
    }

    func testWrongProcessAndPermissionsStopBeforeAX() {
        let changes: [(Page) -> Void] = [
            { $0.front = false }, { $0.bundle = "com.google.Chrome.beta" }, { $0.signed = false },
            { $0.regular = false }, { $0.count = 2 }, { $0.allowed = false }, { $0.posting = false }
        ]
        for change in changes {
            let page = Page()
            change(page)
            let result = page.resolver().bind(owner: page.pid, window: page.bounds)
            XCTAssertEqual(result, !page.allowed ? .refused(.chromeAX) : !page.posting ? .refused(.postEvent) : .unsupported)
            XCTAssertEqual(page.appReads, 0)
        }
    }

    func testInvalidRangeMalformedUTF16AndSplitGraphemesRefuse() {
        let invalid: [([UInt16], Int, Int)] = [(Array("a🙂b".utf16), 2, 0), (Array("a🙂b".utf16), 1, 1),
                                          (Array("e\u{301}".utf16), 1, 1), ([0xD800], 0, 0),
                                          ([97], -1, 0), ([97], 0, -1), ([97], Int.max, 0), ([97], 1, Int.max)]
        for (units, location, length) in invalid {
            let page = Page()
            page.value = units
            page.range = NSRange(location: location, length: length)
            guard case .refused = page.resolver().bind(owner: page.pid, window: page.bounds)
            else { return XCTFail("invalid range admitted") }
        }
    }

    func testDriftDuringSpeechOrEventPreparationCannotSpendThePress() throws {
        let changes: [(Page) -> Void] = [
            { $0.process = NSObject() }, { $0.front = false }, { $0.signed = false }, { $0.window = NSObject() },
            { $0.web = NSObject() }, { $0.field = NSObject() }, { $0.role = "AXTextArea" }, { $0.inPage = false },
            { $0.range.location = 0 }, { $0.range.length = 0 }, { $0.value[0] = 65 }, { $0.unreadable = true },
            { $0.allowed = false }, { $0.posting = false }, { $0.secure = true }, { $0.held = true },
            { $0.subrole = "AXSecureTextField" }, { $0.editable = .value(false) }, { $0.time += .seconds(26) },
            { $0.onRead = { $0.focused = false } }, { $0.onRead = { $0.time += .seconds(1) } }
        ]
        for late in [false, true] {
            for (i, change) in changes.enumerated() {
                let page = Page(), typing = page.resolver()
                page.range.length = 1
                let token = try bind(page, typing)
                if late { page.onPrepare = change } else { change(page) }
                let command = ImageGuideChromeLiteral("Type Hello")
                guard case .refused = typing.insert(token, literal: command, valid: { true })
                else { return XCTFail("drift \(i) late \(late)") }
                XCTAssertTrue(page.payloads.isEmpty)
                XCTAssertEqual(typing.insert(token, literal: command, valid: { true }), .refused(.stopped))
            }
        }
    }

    func testSameLengthEditDuringFinalObservationAndLateReadbackRefuse() throws {
        let page = Page(), typing = page.resolver()
        let token = try bind(page, typing)
        let literal = ImageGuideChromeLiteral("Type Z")
        page.onPrepare = { $0.onRead = { $0.value[0] = 65 } }
        XCTAssertEqual(typing.insert(token, literal: literal, valid: { true }), .refused(.changed))
        XCTAssertTrue(page.payloads.isEmpty)

        let after = Page(), other = after.resolver()
        let next = try bind(after, other)
        after.onDispatch = { state in
            state.apply()
            state.onPause = { if $0.pauses.count == 2 { $0.onRead = { $0.value[0] = 65 } } }
        }
        XCTAssertEqual(other.insert(next, literal: literal, valid: { true }), .unconfirmed)
        XCTAssertEqual(after.recipients, [after.pid])
    }

    func testMultilineTextareaAndCanonicallyEquivalentReplacementUseExactUnits() throws {
        let page = Page(), typing = page.resolver()
        page.role = "AXTextArea"
        page.value = Array("a\ne\u{301}\n🙂".utf16)
        page.range = NSRange(location: 2, length: 2)
        let token = try bind(page, typing)
        let literal = ImageGuideChromeLiteral("Type é")
        XCTAssertEqual(typing.insert(token, literal: literal, valid: { true }), .typed)
        XCTAssertEqual(page.value, Array("a\né\n🙂".utf16))
        XCTAssertEqual(page.range, NSRange(location: 3, length: 0))

        let next = try bind(page, typing)
        page.onDispatch = { state in
            state.apply()
            state.value = Array("a\néé\n🙂".decomposedStringWithCanonicalMapping.utf16)
        }
        XCTAssertEqual(typing.insert(next, literal: literal, valid: { true }), .unconfirmed)
        XCTAssertEqual(page.recipients, [page.pid, page.pid])
    }

    func testColdFocusDelayedReadbackAndStabilityOnlyPoll() throws {
        let page = Page(), typing = page.resolver()
        page.cold = true
        page.held = true
        let token = try bind(page, typing)
        page.held = false
        page.onDispatch = nil
        page.onPause = { if $0.pauses.count == 3 { $0.apply() } }
        XCTAssertEqual(typing.insert(token, literal: ImageGuideChromeLiteral("Type é"), valid: { true }), .typed)
        XCTAssertEqual(page.pauses, [0.1, 0.05, 0.1, 0.3])
        XCTAssertEqual(page.recipients, [page.pid])
        XCTAssertEqual(page.preparations, 1)
    }

    func testUncertainDeliveryCannotRetryOrPollPastAnUnexpectedState() throws {
        let changes: [(Page) -> Void] = [
            { _ in }, { $0.apply(); $0.range.location -= 1 }, { $0.apply(); $0.range.length = 1 },
            { $0.apply(); $0.value[0] = 65 }, { $0.apply(); $0.value[2] = 88 },
            { $0.apply(); $0.field = NSObject() }, { $0.apply(); $0.web = NSObject() },
            { $0.apply(); $0.posting = false }, { $0.apply(); $0.subrole = "AXSecureTextField" },
            { $0.apply(); $0.time += .seconds(2) }, { $0.apply(); $0.unreadable = true },
            { $0.apply(); $0.onPause = { if $0.pauses.count == 2 { $0.value[0] = 65 } } }
        ]
        for (i, change) in changes.enumerated() {
            let page = Page(), typing = page.resolver()
            let token = try bind(page, typing)
            page.onDispatch = change
            let command = ImageGuideChromeLiteral("Type X")
            XCTAssertEqual(typing.insert(token, literal: command, valid: { true }), .unconfirmed, "case \(i)")
            XCTAssertEqual(typing.insert(token, literal: command, valid: { true }), .refused(.stopped))
            XCTAssertEqual(page.preparations, 1)
            XCTAssertEqual(page.recipients, [page.pid])
            if i == 0 { XCTAssertEqual(page.pauses, ImageGuideChromeTyping.settleWaits) }
            if i == 1 { XCTAssertEqual(page.pauses, [0.05]) }
        }
    }
}

/// Exercise the final transcript through the actual pill and route selector.
@MainActor private final class PageDriver: ImageGuidePillDriver {
    let targets: ImageGuideTypingTargets
    let page: Page
    let accessProblem: String? = nil
    var heard: (@MainActor (ImageGuideVoiceReport) -> Void)?
    var answers = 0
    init(_ page: Page) {
        self.page = page
        let editor = FakeSemanticTarget()
        editor.bundle = page.bundle
        targets = ImageGuideTypingTargets(textEdit: ImageGuideSemanticTyping(profiles: [.textEdit], access: editor),
                                          chrome: page.resolver())
    }

    var typingApp: String? { targets.matchedApp }
    var chromeMatched: Bool { targets.chromeMatched }
    func bindTyping(owner: Int32, window: CGRect, scope: ImageGuideTypeScope) -> ImageGuideTypeBinding {
        targets.bind(owner: owner, window: window, scope: scope)
    }
    func insertChromeLiteral(_ literal: ImageGuideChromeLiteral, token: ImageGuideTypeToken,
                             valid: () -> Bool) -> ImageGuideTypeOutcome {
        targets.insert(token, literal: literal, valid: valid)
    }
    func insertLiteral(_ token: ImageGuideTypeToken, valid: () -> Bool) -> ImageGuideTypeOutcome {
        XCTFail("unexpected TextEdit route")
        return .refused(.stopped)
    }
    func releaseTyping() { targets.release() }
    func capture(owner: Int32, valid: @escaping @MainActor () -> Bool,
                 finish: @escaping @MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void) {
        guard let image = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
            .makeImage() else { return XCTFail("image") }
        finish(.success(ImageGuidePillShot(image: image, bounds: page.bounds)))
    }
    func recognize(_ image: CGImage, session: UUID, until limit: ContinuousClock.Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool {
        finish(ImageGuideEvidence.reduce(count: 1) { _ in ("Type from OCR", 1) })
        return true
    }
    func listen(until limit: ContinuousClock.Instant, report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
        heard = report
        report(.recording)
    }
    func answer(_ text: String, from evidence: ImageGuideEvidence) async -> String? {
        answers += 1
        return "Type from model"
    }
    func cancelRead(_ session: UUID) {}
    func silence() {}
}

extension ImageGuideChromeTypingTests {
    func testFinalSpeechOnlyNoGreetingFallbackOrDuplicateDelivery() async throws {
        for words in ["Type hello from iris!", "Type 💡", "Type hello\nsend", "What is shown?"] {
            let page = Page(), driver = PageDriver(page), session = ImageGuidePillSession(driver: driver)
            let done = expectation(description: words)
            var last: ImageGuidePillSession.Stage?
            session.start(owner: page.pid, validSurface: { true }, update: {
                last = $0
                if $0.expanded { done.fulfill() }
            }, close: {})
            let report = try XCTUnwrap(driver.heard)
            XCTAssertTrue(page.payloads.isEmpty)
            report(.heard(words))
            await fulfillment(of: [done], timeout: 2)
            report(.heard("Type late"))
            if let literal = ImageGuideChromeLiteral(words) {
                XCTAssertEqual(page.payloads, [literal.units])
                XCTAssertEqual(last, .answer("Typed in Chrome."))
            } else {
                XCTAssertTrue(page.payloads.isEmpty)
            }
            XCTAssertEqual(driver.answers, words == "What is shown?" ? 1 : 0)
            session.cancel()
        }
    }

    func testReleaseRebindCancellationAndCreationFailureAreTerminal() throws {
        let page = Page(), typing = page.resolver()
        let command = ImageGuideChromeLiteral("Type X")
        let old = try bind(page, typing)
        let current = try bind(page, typing)
        XCTAssertEqual(typing.insert(old, literal: command, valid: { true }), .refused(.stopped))
        typing.release()
        XCTAssertEqual(typing.insert(current, literal: command, valid: { true }), .refused(.stopped))
        let cancelled = try bind(page, typing)
        XCTAssertEqual(typing.insert(cancelled, literal: command, valid: { false }), .refused(.stopped))
        page.creates = false
        let failed = try bind(page, typing)
        XCTAssertEqual(typing.insert(failed, literal: command, valid: { true }), .refused(.stopped))
        XCTAssertTrue(page.payloads.isEmpty)
    }
}

extension ImageGuideChromeTypingTests {
    func testLongFinalTranscriptsKeepEveryUnitAndOnlyReplaceTheSelection() throws {
        let left = "左🙂 ", right = " e\u{301}右"
        let mixed = "  👩🏽‍💻 e\u{301} é 🇸🇬。 Click Send!  "
        for role in ["AXTextField", "AXTextArea"] {
            for payload in [String(repeating: "a", count: 21), "a longer message for the blue notebook",
                            mixed, String(repeating: "🙂", count: 256),
                            String(repeating: "界", count: 512 - mixed.utf16.count) + mixed] {
                let page = Page(), driver = PageDriver(page), session = ImageGuidePillSession(driver: driver)
                page.role = role
                page.value = Array((left + "old" + right).utf16)
                page.range = NSRange(location: left.utf16.count, length: 3)
                var last: ImageGuidePillSession.Stage?
                session.start(owner: page.pid, validSurface: { true }, update: { last = $0 }, close: {})
                XCTAssertEqual(last, .listening)
                let report = try XCTUnwrap(driver.heard)
                report(.heard("tYPe " + payload))
                report(.heard("Type duplicate"))
                XCTAssertEqual(last, .answer("Typed in Chrome."))
                XCTAssertEqual(page.payloads, [Array(payload.utf16)])
                XCTAssertEqual(page.recipients, [page.pid])
                XCTAssertEqual(page.value, Array((left + payload + right).utf16))
                XCTAssertEqual(page.range, NSRange(location: left.utf16.count + payload.utf16.count, length: 0))
                XCTAssertEqual(page.pauses, [0.05, 0.3])
                XCTAssertEqual(driver.answers, 0)
                session.cancel()
            }
        }
    }

    func testOversizeOrUnsafeTailRefusesTheEntireCommandBeforePreparation() throws {
        let prefix = String(repeating: "x", count: 511)
        for tail in ["xx", "🙂", "\r", "\n", "\t", "\u{2029}", "\u{2066}", "\u{f700}", "\u{0}"] {
            let page = Page(), driver = PageDriver(page), session = ImageGuidePillSession(driver: driver)
            var last: ImageGuidePillSession.Stage?
            session.start(owner: page.pid, validSurface: { true }, update: { last = $0 }, close: {})
            let report = try XCTUnwrap(driver.heard)
            report(.heard("Type " + prefix + tail))
            report(.heard("Type late"))
            guard case .message(let reason) = last else { return XCTFail("missing refusal") }
            XCTAssertTrue(reason.contains("512"))
            XCTAssertEqual(page.preparations, 0)
            XCTAssertEqual(page.value, Array("abc".utf16))
            XCTAssertEqual(driver.answers, 0)
            session.cancel()
        }
    }

    func testLongReplacementMustFitTheFieldAndLeaveAGraphemeBoundary() throws {
        let payload = String(repeating: "x", count: 512)
        for selected in [511, 512] {
            let page = Page(), typing = page.resolver()
            page.value = Array(repeating: 97, count: 65_536)
            page.range = NSRange(location: 20, length: selected)
            let token = try bind(page, typing)
            let result = typing.insert(token, literal: ImageGuideChromeLiteral("Type " + payload), valid: { true })
            XCTAssertEqual(result, selected == 512 ? .typed : .refused(.selection))
            XCTAssertEqual(page.preparations, selected == 512 ? 1 : 0)
            XCTAssertEqual(page.value.count, 65_536)
        }
        let page = Page(), typing = page.resolver()
        page.value = Array("💻".utf16)
        page.range = NSRange(location: 0, length: 0)
        let token = try bind(page, typing)
        let literal = try XCTUnwrap(ImageGuideChromeLiteral("Type " + String(payload.prefix(500)) + "👩‍"))
        XCTAssertEqual(typing.insert(token, literal: literal, valid: { true }), .refused(.selection))
        XCTAssertTrue(page.payloads.isEmpty)
    }

    func testLongCommandStopsOnCancellationOrLastReadTargetDrift() throws {
        for change in 0...6 {
            let page = Page(), driver = PageDriver(page), session = ImageGuidePillSession(driver: driver)
            var valid = true
            session.start(owner: page.pid, validSurface: { valid }, update: { _ in }, close: {})
            let report = try XCTUnwrap(driver.heard)
            page.onPrepare = { state in
                let finalRead = state.valueReads + 2
                state.onRead = { current in
                    guard current.valueReads == finalRead else { return }
                    switch change {
                    case 0: current.web = NSObject()
                    case 1: current.moved = true
                    case 2: current.field = NSObject()
                    case 3: valid = false
                    case 4: current.count = 2
                    case 5: current.signed = false
                    default: current.range.location = 0
                    }
                }
            }
            report(.heard("Type " + String(repeating: "🙂", count: 256)))
            XCTAssertEqual(page.preparations, 1)
            XCTAssertTrue(page.payloads.isEmpty)
            session.cancel()
            valid = true
            report(.heard("Type late"))
            XCTAssertTrue(page.payloads.isEmpty)
        }
    }

    func testLongPartialOrAlteredDeliveryIsTerminalEvenWithMatchingLength() throws {
        let payload = "e\u{301}" + String(repeating: "界", count: 510)
        let changes: [(Page) -> Void] = [
            { $0.value.insert(contentsOf: payload.utf16.prefix(20), at: 1); $0.range.location += 20 },
            { $0.apply(); $0.value[512] = 65 },
            { $0.apply(); $0.range.location -= 1 },
            { $0.apply(); $0.value[0] = 65 },
            { $0.apply(); $0.value[$0.value.count - 1] = 65 },
            { $0.apply(); $0.onPause = { if $0.pauses.count == 2 { $0.web = NSObject() } } }
        ]
        for change in changes {
            let page = Page(), driver = PageDriver(page), session = ImageGuidePillSession(driver: driver)
            page.onDispatch = change
            var last: ImageGuidePillSession.Stage?
            session.start(owner: page.pid, validSurface: { true }, update: { last = $0 }, close: {})
            let report = try XCTUnwrap(driver.heard)
            report(.heard("Type " + payload))
            report(.heard("Type " + payload))
            XCTAssertEqual(last, .message("I couldn't confirm the typing. It was not retried."))
            XCTAssertEqual(page.preparations, 1)
            XCTAssertEqual(page.payloads, [Array(payload.utf16)])
            session.cancel()
        }
    }

    func testClickTranscriptsHaveNoProductionActionEvenWithABoundField() async throws {
        for words in ["Click Toggle marker", "click Sign in", "Click Buy", "Click Submit", "Click Continue"] {
            let page = Page(), driver = PageDriver(page), session = ImageGuidePillSession(driver: driver)
            let done = expectation(description: words)
            session.start(owner: page.pid, validSurface: { true }, update: {
                if $0.expanded { done.fulfill() }
            }, close: {})
            let report = try XCTUnwrap(driver.heard)
            report(.heard(words))
            await fulfillment(of: [done], timeout: 2)
            report(.heard("Type late"))
            XCTAssertEqual(page.preparations, 0)
            XCTAssertTrue(page.payloads.isEmpty)
            XCTAssertEqual(page.value, Array("abc".utf16))
            session.cancel()
        }
    }
}
