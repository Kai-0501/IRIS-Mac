import AppKit
import JavaScriptCore
import Security
import XCTest
@testable import IRIS
@testable import ImageGuideCore

/// One scripted element. Children are scripted separately for ambiguity tests.
private final class Node {
    let role: String
    let parent: Node?
    var subrole: String?
    var fieldID: String?
    var address: String?
    var protected: Bool?
    var focused: Bool? = true
    var main: Bool? = true
    var frame: CGRect?
    var settable: Bool? = true
    var units: [UInt16] = Array(ImageGuideChromeFixture.text.utf16)
    var selection: NSRange? = NSRange(location: 9, length: 0)
    var unreadable = false

    init(_ role: String, in parent: Node? = nil) {
        self.role = role
        self.parent = parent
    }
}

/// A scripted Chrome showing the fixture. It shows how IRIS decides, not how any
/// browser behaves. No Accessibility element, permission check or process is used.
@MainActor private final class FakeChrome: M11FixtureAccess, M11Keyboard {
    nonisolated static let bounds = CGRect(x: 120, y: 80, width: 900, height: 700)
    nonisolated static let run = "/private/tmp/iris-m11-chromium.aB3dE6gH"
    nonisolated static let page = "file://" + run + "/greeting.html"
    nonisolated static let launch = [
        "/browser", "--user-data-dir=" + run + "/profile", "--no-first-run", "--no-default-browser-check",
        "--disable-extensions", "--disable-sync", "--disable-background-networking", "--disable-component-update",
        "--use-mock-keychain", page
    ]
    private final class App {}

    // Identity.
    var bundle = "com.google.Chrome", regular = true, front = true, running = 1, genuine = true, allowed = true
    var launch: [String]? = FakeChrome.launch
    private(set) var trustChecks = 0

    // Page.
    private let app = App()
    var window: Node
    let otherWindow = FakeChrome.makeWindow()
    let toolbar: Node, web: Node
    let address: Node, decoy: Node, password: Node
    var field: Node
    /// Nil is the observed -25212.
    var focus: Node?
    var focusFails = false

    // Time and hooks.
    var time = ContinuousClock.now
    private(set) var pauses: [TimeInterval] = []
    private(set) var asked: [String] = []
    private(set) var looks = 0, textReads = 0
    var onLook: ((FakeChrome) -> Void)?
    var onWake: ((FakeChrome) -> Void)?
    var onPause: ((FakeChrome) -> Void)?
    /// After the text was read and before the write.
    var onTextRead: ((FakeChrome) -> Void)?
    var textUnreadable = false

    // The write.
    private(set) var inserted: [String] = []
    var instance = NSObject()
    var windows: Int? = 1
    var appFront = true, showReceipt = true, readableTree = true, pinned = true
    var extra: [Node] = []
    var evidence: Node
    var creates = true, applies = true, posting = true, claimed = false
    var secure = false, layout = true, modifiers = false
    private(set) var recipients: [pid_t] = [], postChecks = 0
    var onClaim: ((FakeChrome) -> Void)?
    var onDispatch: ((FakeChrome) -> Void)?
    /// Waits before the page shows the edit. Zero applies it at once.
    var delay = 0
    var onApplied: ((FakeChrome) -> Void)?
    private var due: Int?

    private static func makeWindow() -> Node {
        let window = Node("AXWindow")
        window.subrole = "AXStandardWindow"
        window.frame = bounds
        return window
    }

    init() {
        window = Self.makeWindow()
        toolbar = Node("AXGroup", in: window)
        address = Node("AXTextField", in: toolbar)
        web = Node("AXWebArea", in: Node("AXGroup", in: window))
        web.address = Self.page
        decoy = Node("AXTextArea", in: web)
        decoy.fieldID = "iris-m11-decoy-field"
        password = Node("AXTextField", in: web)
        password.subrole = "AXSecureTextField"
        field = Node("AXTextArea", in: Node("AXGroup", in: web))
        field.fieldID = ImageGuideChromeFixture.fieldID
        evidence = Node("AXTextField", in: web)
        evidence.fieldID = "iris-m11-delivery-evidence"
        evidence.units = Array(ImageGuideChromeFixture.pristine.utf16)
        focus = field
    }

    /// The same page loaded again: equal facts, another element.
    func reload() {
        let fresh = Node("AXTextArea", in: field.parent)
        fresh.fieldID = field.fieldID
        field = fresh
        focus = fresh
    }

    var text: String { String(decoding: field.units, as: UTF16.self) }

    func foreground(_ pid: pid_t) -> (bundleIdentifier: String, regular: Bool, instance: NSObject)? {
        front ? (bundle, regular, instance) : nil
    }
    func copies() -> Int { running }
    func signed(_ pid: pid_t) -> Bool { genuine }
    func arguments(_ pid: pid_t) -> [String]? { launch }
    func trusted() -> Bool { trustChecks += 1; return allowed }

    func application(_ pid: pid_t) -> AnyObject? { app }
    func wake(_ app: AnyObject) { asked.append("wake"); onWake?(self) }
    func same(_ a: AnyObject, _ b: AnyObject) -> Bool { a === b }

    private func reply<T>(_ value: T?) -> ImageGuideChromeReply<T> {
        guard let value else { return .missing }
        return .value(value)
    }

    func link(_ source: AnyObject, _ link: ImageGuideChromeLink) -> ImageGuideChromeReply<AnyObject> {
        switch link {
        case .focusedWindow:
            asked.append("focused-window")
            looks += 1
            onLook?(self)
            return .value(window)
        case .focusedElement:
            asked.append("focused-element")
            if focusFails { return .failed }
            guard let focus else { return .missing }
            return .value(focus)
        case .parent:
            asked.append("parent")
            guard let parent = (source as? Node)?.parent else { return .missing }
            return .value(parent)
        case .window:
            asked.append("window")
            guard var node = source as? Node else { return .failed }
            while let parent = node.parent { node = parent }
            return .value(node)
        }
    }

    func text(_ source: AnyObject, _ text: ImageGuideChromeText) -> ImageGuideChromeReply<String> {
        asked.append(text == .role ? "role" : "subrole")
        guard let node = source as? Node, !node.unreadable else { return .failed }
        return text == .role ? .value(node.role) : reply(node.subrole)
    }

    func flag(_ source: AnyObject, _ flag: ImageGuideChromeFlag) -> ImageGuideChromeReply<Bool> {
        if flag == .frontmost { return .value(appFront) }
        guard let node = source as? Node else { return .failed }
        switch flag {
        case .frontmost: return .failed
        case .focused: asked.append("focused"); return reply(node.focused)
        case .protected: asked.append("protected"); return reply(node.protected)
        case .main: asked.append("main"); return reply(node.main)
        }
    }

    func matches(_ source: AnyObject, _ mark: ImageGuideChromeMark, _ expected: String) -> ImageGuideChromeReply<Bool> {
        guard let node = source as? Node else { return .failed }
        asked.append(mark == .fieldID ? "field-id" : "page-address")
        return reply((mark == .fieldID ? node.fieldID : node.address).map { $0 == expected })
    }

    func frame(_ window: AnyObject) -> ImageGuideChromeReply<CGRect> { reply((window as? Node)?.frame) }
    func characters(_ field: AnyObject) -> ImageGuideChromeReply<Int> { reply((field as? Node)?.units.count) }
    func selection(_ field: AnyObject) -> ImageGuideChromeReply<NSRange> { reply((field as? Node)?.selection) }
    func selectedTextSettable(_ field: AnyObject) -> ImageGuideChromeReply<Bool> { reply((field as? Node)?.settable) }

    func windowCount(_ app: AnyObject) -> ImageGuideChromeReply<Int> { reply(windows) }

    func children(_ node: AnyObject, limit: Int) -> ImageGuideChromeReply<[AnyObject]> {
        guard node === web, readableTree else { return .failed }
        return .value(([field, decoy, password] + (showReceipt ? [evidence] : []) + extra))
    }

    func units(_ element: AnyObject) -> [UInt16]? {
        if element === evidence {
            asked.append("receipt")
            return evidence.units
        }
        XCTAssertTrue(element === field)
        asked.append("value")
        textReads += 1
        let found = field.units
        if inserted.isEmpty { onTextRead?(self) }
        return textUnreadable ? nil : found
    }

    func checkFixture(_ page: String, claim: Bool) -> Bool {
        guard pinned else { return false }
        guard claim else { return true }
        asked.append("claim")
        guard !claimed else { return false }
        claimed = true
        onClaim?(self)
        return true
    }

    func mayPost() -> Bool { postChecks += 1; return posting }
    func secureInput() -> Bool { secure }
    func plainLayout() -> Bool { layout }
    func modifiersDown() -> Bool { modifiers }

    func prepareGreeting(for pid: pid_t) -> ImageGuidePreparedPress? {
        asked.append("prepare")
        guard creates else { return nil }
        return ImageGuidePreparedPress { [self] in
            asked.append("dispatch")
            recipients.append(pid)
            inserted.append("Hello from IRIS")
            onDispatch?(self)
            if applies { if delay == 0 { apply() } else { due = delay } }
        }
    }

    /// At the caret of that moment, as a page would.
    private func apply() {
        let literal = Array("Hello from IRIS".utf16)
        guard let selection = field.selection else { return XCTFail("no caret") }
        field.units.insert(contentsOf: literal, at: selection.location)
        field.selection = NSRange(location: selection.location + literal.count, length: 0)
        evidence.units = Array(ImageGuideChromeFixture.delivered.utf16)
        onApplied?(self)
    }

    func pause(_ seconds: TimeInterval) {
        pauses.append(seconds)
        time += .seconds(seconds)
        onPause?(self)
        guard let left = due else { return }
        due = left > 1 ? left - 1 : nil
        if left == 1 { apply() }
    }
}

@MainActor private func makeTyping(_ chrome: FakeChrome) -> M11FixtureTyping {
    M11FixtureTyping(access: chrome, keyboard: chrome, now: { chrome.time })
}

@MainActor final class ImageGuideChromeFixtureTests: XCTestCase {
    private var pid: pid_t { getpid() + 1 }
    private var bounds: CGRect { FakeChrome.bounds }
    private var original: String { ImageGuideChromeFixture.text }

    private func bound(_ typing: M11FixtureTyping, _ label: String = "",
                       file: StaticString = #filePath, line: UInt = #line) throws -> ImageGuideTypeToken {
        guard case .bound(let token) = typing.bind(owner: pid, window: bounds) else {
            XCTFail("not bound " + label, file: file, line: line)
            throw ImageGuideTypeRefusal.context
        }
        return token
    }

    // MARK: The one supported case

    func testTheFocusedFixtureFieldReceivesTheLiteralOnceAtItsCaret() throws {
        let chrome = FakeChrome(), typing = makeTyping(chrome)
        let token = try bound(typing)
        XCTAssertEqual(chrome.textReads, 0)
        XCTAssertFalse(chrome.asked.contains("wake"))
        XCTAssertEqual(typing.matchedApp, "Chrome test")
        XCTAssertEqual(typing.insert(token, valid: { true }), .typed)
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
        XCTAssertEqual(chrome.inserted, ["Hello from IRIS"])
        XCTAssertEqual(chrome.recipients, [pid])
        XCTAssertEqual(chrome.text, "SyntheticHello from IRIS probe text")
        XCTAssertEqual(chrome.field.selection, NSRange(location: 24, length: 0))
        XCTAssertEqual(chrome.trustChecks, 11)
        XCTAssertEqual(chrome.postChecks, 11)
        XCTAssertEqual(chrome.asked.filter { ["value", "receipt", "prepare", "claim", "dispatch"].contains($0) },
                       ["value", "receipt", "prepare", "claim", "value", "receipt", "dispatch",
                        "value", "receipt", "value", "receipt"])
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .refused(.unverifiable))
    }

    /// The observed baseline: no focused element until the application role is read.
    func testColdFocusIsReadAgainAfterTheRoleReadWithinTheLimit() throws {
        let chrome = FakeChrome(), typing = makeTyping(chrome)
        chrome.focus = nil
        chrome.onWake = { $0.onPause = { if $0.pauses.count == 2 { $0.focus = $0.field } } }
        let token = try bound(typing)
        XCTAssertEqual(chrome.asked.filter { $0 == "wake" }.count, 1)
        XCTAssertEqual(chrome.pauses, [0.1, 0.25])
        XCTAssertEqual(typing.insert(token, valid: { true }), .typed)

        let never = FakeChrome(), unanswered = makeTyping(never)
        never.focus = nil
        XCTAssertEqual(unanswered.bind(owner: pid, window: bounds), .refused(.context))
        XCTAssertEqual(never.pauses, M11FixtureTyping.wakeWaits)
        XCTAssertTrue(never.inserted.isEmpty)
    }

    // MARK: Identity, before any Accessibility

    func testAnOrdinaryProfileOrAnyOtherLaunchIsNeverAskedAboutOrRead() {
        var launches: [[String]?] = [
            nil, [], ["/browser"], ["/browser", "https://example.com"],
            FakeChrome.launch + ["--force-renderer-accessibility"], FakeChrome.launch + ["--remote-debugging-port=0"],
            FakeChrome.launch + ["https://example.com"], FakeChrome.launch + [FakeChrome.launch[2]],
            FakeChrome.launch + ["--user-data-dir=/Users/x/Library/Application Support/Google/Chrome"]
        ]
        for index in 1..<FakeChrome.launch.count {
            var fewer = FakeChrome.launch
            fewer.remove(at: index)
            launches.append(fewer)
        }
        for folder in ["/Users/x/Library/Application Support/Google/Chrome", "/private/tmp/iris-m11-chromium.",
                       "/private/tmp/iris-m11-chromium.aB3dE6g", "/private/tmp/iris-m11-chromium.aB3dE6gHx",
                       "/private/tmp/iris-m11-chromium.aB3/../x", "/tmp/iris-m11-chromium.aB3dE6gH",
                       FakeChrome.run + "/..", ""] {
            launches.append(FakeChrome.launch.map { $0.replacingOccurrences(of: FakeChrome.run, with: folder) })
        }
        // The approved folder, but another page.
        launches.append(Array(FakeChrome.launch.dropLast()) + ["file://" + FakeChrome.run + "/other.html"])
        launches.append(Array(FakeChrome.launch.dropLast()) + ["file:///private/tmp/iris-m11-chromium.zZ9yY8xX/greeting.html"])
        for name in ["probe.html", "delivery.html"] {
            launches.append(Array(FakeChrome.launch.dropLast()) + ["file://" + FakeChrome.run + "/" + name])
        }
        for launch in launches {
            let chrome = FakeChrome(), typing = makeTyping(chrome)
            chrome.launch = launch
            XCTAssertEqual(typing.bind(owner: pid, window: bounds), .unsupported, "\(launch ?? [])")
            XCTAssertNil(typing.matchedApp)
            XCTAssertEqual(chrome.trustChecks, 0)
            XCTAssertTrue(chrome.asked.isEmpty)
        }
        XCTAssertEqual(ImageGuideChromeFixture.page(launchedWith: FakeChrome.launch), FakeChrome.page)
    }

    func testAnInvalidSignatureOtherBrowserOrSecondCopyStopsBeforeConsent() {
        let changes: [(FakeChrome) -> Void] = [
            { $0.genuine = false }, { $0.bundle = "com.google.Chrome.beta" }, { $0.bundle = "org.chromium.Chromium" },
            { $0.bundle = "com.google.chrome.for.testing" }, { $0.bundle = "com.apple.Safari" },
            { $0.regular = false }, { $0.front = false }, { $0.running = 2 }, { $0.running = 0 }
        ]
        for (index, change) in changes.enumerated() {
            let chrome = FakeChrome(), typing = makeTyping(chrome)
            change(chrome)
            XCTAssertEqual(typing.bind(owner: pid, window: bounds), .unsupported, "case \(index)")
            XCTAssertEqual(chrome.trustChecks, 0, "case \(index)")
            XCTAssertTrue(chrome.asked.isEmpty, "case \(index)")
        }
        let chrome = FakeChrome(), typing = makeTyping(chrome)
        for owner in [getpid(), 0, -1] { XCTAssertEqual(typing.bind(owner: owner, window: bounds), .unsupported) }
        XCTAssertTrue(chrome.asked.isEmpty)
    }

    func testMissingConsentRefusesBeforeAnyAccessibilityRead() {
        let chrome = FakeChrome(), typing = makeTyping(chrome)
        chrome.allowed = false
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .refused(.chromeAX))
        XCTAssertEqual(chrome.postChecks, 0)
        XCTAssertTrue(chrome.asked.isEmpty)
        XCTAssertEqual(typing.matchedApp, "Chrome test")
    }

    // MARK: Wrong targets

    func testEveryWrongTargetRefusesWithoutReadingTextOrWriting() {
        func editor(in parent: Node?) -> Node {
            let node = Node("AXTextArea", in: parent)
            node.fieldID = ImageGuideChromeFixture.fieldID
            return node
        }
        let cases: [(String, ImageGuideTypeRefusal, (FakeChrome) -> Void)] = [
            ("address bar", .role, { $0.focus = $0.address }),
            ("decoy field", .role, { $0.focus = $0.decoy }),
            ("page only", .role, { $0.focus = $0.web }),
            ("window only", .context, { $0.focus = $0.window }),
            ("secure field", .secure, { $0.focus = $0.password }),
            ("protected field", .secure, { $0.field.protected = true }),
            ("no id", .role, { $0.field.fieldID = nil }),
            ("single-line field with the id", .role, {
                let node = Node("AXTextField", in: $0.web)
                node.fieldID = ImageGuideChromeFixture.fieldID
                $0.focus = node
            }),
            ("browser control with the id", .role, { $0.focus = editor(in: $0.toolbar) }),
            ("field of another window", .context, { $0.focus = editor(in: $0.otherWindow) }),
            ("frame inside another page", .context, {
                let inner = Node("AXWebArea", in: $0.web)
                inner.address = FakeChrome.page
                $0.focus = editor(in: inner)
            }),
            ("too deep", .context, {
                var node = $0.web
                for _ in 0..<M11FixtureTyping.maximumClimb { node = Node("AXGroup", in: node) }
                $0.focus = editor(in: node)
            }),
            ("website", .context, { $0.web.address = "https://example.com/greeting.html" }),
            ("other local file", .context, { $0.web.address = "file://" + FakeChrome.run + "/other.html" }),
            ("fixture with a fragment", .context, { $0.web.address = FakeChrome.page + "#x" }),
            ("no address", .context, { $0.web.address = nil }),
            ("moved window", .context, { $0.window.frame = FakeChrome.bounds.offsetBy(dx: 40, dy: 0) }),
            ("no frame", .context, { $0.window.frame = nil }),
            ("dialog", .context, { $0.window.subrole = "AXDialog" }),
            ("not main", .context, { $0.window.main = false }),
            ("not focused", .context, { $0.field.focused = false }),
            ("focus unknown", .context, { $0.field.focused = nil }),
            ("not settable", .role, { $0.field.settable = false }),
            ("settable unknown", .role, { $0.field.settable = nil }),
            ("selection", .selection, { $0.field.selection = NSRange(location: 2, length: 3) }),
            ("wrong collapsed caret", .unverifiable, { $0.field.selection = NSRange(location: 10, length: 0) }),
            ("caret outside", .selection, { $0.field.selection = NSRange(location: 21, length: 0) }),
            ("negative caret", .selection, { $0.field.selection = NSRange(location: -1, length: 0) }),
            ("no caret", .unverifiable, { $0.field.selection = nil }),
            ("other length", .unverifiable, { $0.field.units.removeLast() }),
            ("empty", .unverifiable, { $0.field.units = []; $0.field.selection = NSRange(location: 0, length: 0) }),
            ("unreadable page", .failed, { $0.web.unreadable = true }),
            ("unreadable field", .failed, { $0.field.unreadable = true }),
            ("focus error", .failed, { $0.focusFails = true })
        ]
        for (name, reason, change) in cases {
            let chrome = FakeChrome(), typing = makeTyping(chrome)
            change(chrome)
            XCTAssertEqual(typing.bind(owner: pid, window: bounds), .refused(reason), name)
            XCTAssertEqual(chrome.textReads, 0, name)
            XCTAssertTrue(chrome.inserted.isEmpty, name)
        }
    }

    func testASecureFieldIsAskedNothingElseAndNotWaitedFor() {
        let secure = FakeChrome()
        secure.focus = secure.password
        XCTAssertEqual(makeTyping(secure).bind(owner: pid, window: bounds), .refused(.secure))
        XCTAssertEqual(secure.asked, ["focused-window", "focused-element", "subrole"])
        XCTAssertTrue(secure.pauses.isEmpty)
        let protected = FakeChrome()
        protected.field.protected = true
        XCTAssertEqual(makeTyping(protected).bind(owner: pid, window: bounds), .refused(.secure))
        XCTAssertEqual(protected.asked, ["focused-window", "focused-element", "subrole", "protected"])
    }

    // MARK: Drift between the bind and the write

    func testDriftDuringSpeechOrTheTextReadNeverWrites() throws {
        let cases: [(String, ImageGuideTypeRefusal, (FakeChrome) -> Void)] = [
            ("focus to the decoy", .role, { $0.focus = $0.decoy }),
            ("focus to the address bar", .role, { $0.focus = $0.address }),
            ("focus to the secure field", .secure, { $0.focus = $0.password }),
            ("focus lost", .context, { $0.focus = nil }),
            ("became protected", .secure, { $0.field.protected = true }),
            ("page reloaded", .changed, { $0.reload() }),
            ("page left", .context, { $0.web.address = "https://example.com/" }),
            ("other window", .context, { $0.window = $0.otherWindow }),
            ("window moved", .context, { $0.window.frame = FakeChrome.bounds.offsetBy(dx: 0, dy: 30) }),
            ("caret moved", .changed, { $0.field.selection = NSRange(location: 4, length: 0) }),
            ("text selected", .selection, { $0.field.selection = NSRange(location: 0, length: 4) }),
            ("text added", .changed, { $0.field.units.append(33) }),
            ("not settable", .role, { $0.field.settable = false }),
            ("signature lost", .target, { $0.genuine = false }),
            ("other process", .target, { $0.launch = ["/browser"] }),
            ("other disposable run", .target, { chrome in
                chrome.launch = FakeChrome.launch.map { $0.replacingOccurrences(of: "aB3dE6gH", with: "zZ9yY8xX") }
            }),
            ("reused PID", .target, { $0.instance = NSObject() }),
            ("second copy", .target, { $0.running = 2 }),
            ("another app in front", .target, { $0.front = false }),
            ("consent withdrawn", .chromeAX, { $0.allowed = false }),
            ("no answer", .failed, { $0.focusFails = true })
        ]
        for duringRead in [false, true] {
            for (name, reason, change) in cases {
                let label = name + (duringRead ? " during the read" : ""), chrome = FakeChrome(), typing = makeTyping(chrome)
                let token = try bound(typing, label)
                // The read itself checks its element, so a reload is applied after it.
                if duringRead { chrome.onTextRead = change } else { change(chrome) }
                XCTAssertEqual(typing.insert(token, valid: { true }), .refused(reason), label)
                XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped), label)
                XCTAssertEqual(chrome.textReads, duringRead ? 1 : 0, label)
                XCTAssertTrue(chrome.inserted.isEmpty, label)
            }
        }
    }

    func testOtherTextOfTheSameLengthOrUnreadableTextNeverWrites() throws {
        let changes: [(FakeChrome) -> Void] = [
            { $0.field.units[0] = 115 }, { $0.field.units = Array(repeating: 32, count: 20) }, { $0.textUnreadable = true }
        ]
        for change in changes {
            let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
            change(chrome)
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.unverifiable))
            XCTAssertTrue(chrome.inserted.isEmpty)
        }
    }

    func testTimeoutsBeforeTheWriteRefuse() throws {
        let late: (FakeChrome) -> Void = { $0.time += .seconds(1) }
        let binding = FakeChrome()
        binding.onLook = late
        XCTAssertEqual(makeTyping(binding).bind(owner: pid, window: bounds), .refused(.failed))
        XCTAssertTrue(binding.pauses.isEmpty)

        let checking = FakeChrome(), first = makeTyping(checking), early = try bound(first)
        checking.onLook = late
        XCTAssertEqual(first.insert(early, valid: { true }), .refused(.failed))
        let reading = FakeChrome(), second = makeTyping(reading), token = try bound(second)
        reading.onTextRead = late
        XCTAssertEqual(second.insert(token, valid: { true }), .refused(.failed))
        for chrome in [binding, checking, reading] { XCTAssertTrue(chrome.inserted.isEmpty) }
    }

    func testAnEndedSessionOrReleasedBindingNeverWrites() throws {
        let chrome = FakeChrome(), typing = makeTyping(chrome)
        XCTAssertEqual(typing.insert(try bound(typing), valid: { false }), .refused(.stopped))
        var valid = true
        chrome.onLook = { _ in valid = false } // dismissed during the first check
        let token = try bound(typing)
        valid = true
        XCTAssertEqual(typing.insert(token, valid: { valid }), .refused(.stopped))
        chrome.onLook = nil
        chrome.onTextRead = { _ in valid = false }
        valid = true
        XCTAssertEqual(typing.insert(try bound(typing), valid: { valid }), .refused(.stopped))
        chrome.onTextRead = nil
        let old = try bound(typing), new = try bound(typing)
        XCTAssertEqual(typing.insert(old, valid: { true }), .refused(.stopped))
        typing.release()
        XCTAssertEqual(typing.insert(new, valid: { true }), .refused(.stopped))
        XCTAssertNil(typing.matchedApp)
        XCTAssertTrue(chrome.inserted.isEmpty)
    }

    // MARK: After the write

    /// Chrome's page applies an edit in another process, so it can show up later.
    func testALateResultIsWaitedForByReadingOnly() throws {
        for delay in 1...M11FixtureTyping.settleWaits.count {
            let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
            chrome.delay = delay
            XCTAssertEqual(typing.insert(token, valid: { true }), .typed)
            XCTAssertEqual(chrome.pauses, Array(M11FixtureTyping.settleWaits.prefix(delay))
                + [M11FixtureTyping.stabilityWait])
            XCTAssertEqual(chrome.inserted.count, 1)
        }
    }

    /// The system may drop a posted key silently.
    func testAnAcceptedWriteWithoutAnEffectIsUnconfirmedAndNotRepeated() throws {
        let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
        chrome.applies = false
        XCTAssertEqual(typing.insert(token, valid: { true }), .unconfirmed)
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
        XCTAssertEqual(chrome.pauses, M11FixtureTyping.settleWaits)
        XCTAssertEqual(chrome.inserted.count, 1)
        XCTAssertEqual(chrome.text, original)
    }

    func testEveryUnexpectedPostconditionIsUnconfirmedAfterOneWrite() throws {
        let cases: [(String, (FakeChrome) -> Void)] = [
            ("post without an effect", { $0.applies = false }),
            ("text before changed", { $0.onApplied = { $0.field.units[0] = 88 } }),
            ("literal changed", { $0.onApplied = { $0.field.units[12] = 88 } }),
            ("text after changed", { $0.onApplied = { $0.field.units[34] = 88 } }),
            ("wrong place", { $0.onApplied = { $0.field.units = Array("Hello from IRISSynthetic probe text".utf16) } }),
            ("typed twice", { $0.onApplied = { $0.field.units += Array("Hello from IRIS".utf16) } }),
            ("line added", { $0.onApplied = { $0.field.units.append(10) } }),
            ("field emptied, as after a submit", { $0.onApplied = { $0.field.units = []
                                                                   $0.field.selection = NSRange(location: 0, length: 0) } }),
            ("caret not advanced", { $0.onApplied = { $0.field.selection = NSRange(location: 10, length: 0) } }),
            ("literal left selected", { $0.onApplied = { $0.field.selection = NSRange(location: 10, length: 15) } }),
            ("focus moved", { $0.onApplied = { $0.focus = $0.decoy } }),
            ("page left", { $0.onApplied = { $0.web.address = "https://example.com/" } }),
            ("page reloaded", { $0.onApplied = { $0.reload() } }),
            ("became protected", { $0.onApplied = { $0.field.protected = true } }),
            ("signature lost", { $0.onApplied = { $0.genuine = false } }),
            ("consent withdrawn", { $0.onApplied = { $0.allowed = false } }),
            ("another app in front", { $0.onApplied = { $0.front = false } }),
            ("text unreadable", { $0.onApplied = { $0.textUnreadable = true } }),
            ("no answer", { $0.onApplied = { $0.focusFails = true } }),
            ("late", { $0.onApplied = { $0.time += .seconds(2) } }),
            ("later than every wait", { $0.delay = M11FixtureTyping.settleWaits.count + 1 })
        ]
        for (name, change) in cases {
            let chrome = FakeChrome(), typing = makeTyping(chrome)
            let token = try bound(typing, name)
            change(chrome)
            XCTAssertEqual(typing.insert(token, valid: { true }), .unconfirmed, name)
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped), name)
            XCTAssertEqual(chrome.inserted, ["Hello from IRIS"], name)
        }
        // Dismissed after the write: the result is not claimed.
        let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
        var valid = true
        chrome.onApplied = { _ in valid = false }
        XCTAssertEqual(typing.insert(token, valid: { valid }), .unconfirmed)
        XCTAssertEqual(chrome.inserted.count, 1)
    }

    /// The race that remains. Checks and write are separate steps, so a change after
    /// the last check is found only afterwards. It is reported, not prevented.
    func testAChangeAfterTheLastCheckIsOnlyDetectedNotPrevented() throws {
        let edited = FakeChrome(), first = makeTyping(edited), token = try bound(first)
        edited.onDispatch = { $0.field.units[0] = 115 } // same length, after the last check
        XCTAssertEqual(first.insert(token, valid: { true }), .unconfirmed)
        XCTAssertEqual(edited.inserted.count, 1)

        let moved = FakeChrome(), second = makeTyping(moved), other = try bound(second)
        moved.delay = 1
        moved.onPause = { $0.field.selection = NSRange(location: 6, length: 0) } // before the page applies it
        XCTAssertEqual(second.insert(other, valid: { true }), .unconfirmed)
        XCTAssertEqual(moved.inserted.count, 1)
    }

    func testOnlyOneReadableWindowPageFieldAndReceiptCanBind() {
        let changes: [(FakeChrome) -> Void] = [
            { $0.windows = 0 }, { $0.windows = 2 }, { $0.windows = nil }, { $0.appFront = false },
            { $0.readableTree = false }, { $0.showReceipt = false }, { $0.evidence.protected = true },
            { $0.evidence.subrole = "AXSecureTextField" }, { $0.evidence.fieldID = "unknown" },
            { $0.extra = [$0.field] }, { $0.extra = [$0.evidence] },
            { $0.extra = [Node("AXWebArea", in: $0.web)] },
            { $0.extra = Array(repeating: $0.decoy, count: M11FixtureTyping.maximumNodes) },
            { $0.decoy.fieldID = $0.field.fieldID }, { $0.password.fieldID = $0.evidence.fieldID },
            { $0.onLook = { if $0.looks == 3 { $0.reload() } } }
        ]
        for (index, change) in changes.enumerated() {
            let chrome = FakeChrome()
            change(chrome)
            guard case .refused = makeTyping(chrome).bind(owner: pid, window: bounds) else {
                return XCTFail("Ambiguous or stale target \(index)")
            }
            XCTAssertEqual(chrome.textReads, 0)
            XCTAssertFalse(chrome.asked.contains("receipt"))
            XCTAssertTrue(chrome.inserted.isEmpty)
        }
    }

    func testWrongFixtureAndDeniedPostingStopBeforeAX() {
        let chrome = FakeChrome()
        chrome.pinned = false
        XCTAssertEqual(makeTyping(chrome).bind(owner: pid, window: bounds), .unsupported)
        XCTAssertEqual(chrome.trustChecks, 0)
        chrome.pinned = true
        chrome.posting = false
        XCTAssertEqual(makeTyping(chrome).bind(owner: pid, window: bounds), .refused(.postEvent))
        XCTAssertEqual(chrome.postChecks, 1)
        XCTAssertTrue(chrome.asked.isEmpty)
    }

    func testSecureInputAndIMEBlockBindingButFnCanBeReleasedBeforeSpeech() throws {
        let chrome = FakeChrome(), typing = makeTyping(chrome)
        chrome.secure = true
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .refused(.secure))
        chrome.secure = false
        chrome.layout = false
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .refused(.stopped))
        XCTAssertTrue(chrome.asked.isEmpty)
        chrome.layout = true
        chrome.modifiers = true
        let token = try bound(typing)
        chrome.modifiers = false
        XCTAssertEqual(typing.insert(token, valid: { true }), .typed)
        XCTAssertEqual(chrome.recipients, [pid])
    }

    func testCommandAndLastRecheckRefuseEveryUnsafeChangeWithoutPosting() throws {
        let changes: [(ImageGuideTypeRefusal, (FakeChrome) -> Void)] = [
            (.postEvent, { $0.posting = false }), (.chromeAX, { $0.allowed = false }),
            (.secure, { $0.secure = true }), (.stopped, { $0.layout = false }),
            (.stopped, { $0.modifiers = true }), (.context, { $0.windows = 2 }),
            (.context, { $0.appFront = false }), (.target, { $0.front = false }),
            (.target, { $0.pinned = false }), (.target, { $0.instance = NSObject() }),
            (.context, { $0.extra = [$0.evidence] }), (.context, { $0.showReceipt = false }),
            (.secure, { $0.evidence.protected = true }), (.role, { $0.focus = $0.decoy }),
            (.secure, { $0.focus = $0.password }), (.role, { $0.focus = $0.address }),
            (.changed, { $0.reload() }), (.context, { $0.window = $0.otherWindow }),
            (.changed, { $0.field.selection = NSRange(location: 8, length: 0) }),
            (.selection, { $0.field.selection = NSRange(location: 9, length: 1) }),
            (.unverifiable, { $0.field.units[19] = 88 }),
            (.unverifiable, { $0.evidence.units = Array(ImageGuideChromeFixture.delivered.utf16) }),
            (.changed, { chrome in
                let copy = Node("AXTextField", in: chrome.web)
                copy.fieldID = chrome.evidence.fieldID
                copy.units = chrome.evidence.units
                chrome.evidence = copy
            })
        ]
        for late in [false, true] {
            for (index, pair) in changes.enumerated() {
                let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
                if late { chrome.onClaim = pair.1 } else { pair.1(chrome) }
                XCTAssertEqual(typing.insert(token, valid: { true }), .refused(pair.0), "late=\(late) case=\(index)")
                XCTAssertEqual(chrome.claimed, late)
                XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
                XCTAssertTrue(chrome.inserted.isEmpty)
            }
        }
    }

    func testExpiredTokenEventCreationAndRunClaimFailBeforeDispatch() throws {
        for change: (FakeChrome) -> Void in [
            { $0.time += .seconds(25) }, { $0.creates = false }, { $0.claimed = true }
        ] {
            let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
            change(chrome)
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
            XCTAssertTrue(chrome.inserted.isEmpty)
        }
        let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
        chrome.onClaim = { $0.time += .seconds(1) }
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.failed))
        XCTAssertTrue(chrome.inserted.isEmpty)
    }

    func testEveryReceiptComponentMustMatchOnBothReads() throws {
        let expected = "iris-m11-greeting-1 keydown=1 before=1 input=1 other=0 untrusted=0 type=insertText data=match"
            + " value=match caret=24-24 focus=field"
        XCTAssertEqual(ImageGuideChromeFixture.delivered, expected)
        XCTAssertEqual(ImageGuideChromeFixture.pristine,
                       "iris-m11-greeting-1 keydown=0 before=0 input=0 other=0 untrusted=0 type=none data=none value=start caret=9-9 focus=field")
        let changes = [("keydown=1", "keydown=0"), ("keydown=1", "keydown=2"), ("before=1", "before=0"),
                       ("input=1", "input=2"), ("other=0", "other=1"), ("untrusted=0", "untrusted=1"),
                       ("insertText", "insertCompositionText"), ("data=match", "data=mismatch"),
                       ("value=match", "value=mismatch"), ("24-24", "24-25"), ("field", "elsewhere"),
                       ("field", "field extra"), ("greeting-1", "delivery-1")]
        for (from, to) in changes {
            for late in [false, true] {
                let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
                let bad = Array(expected.replacingOccurrences(of: from, with: to).utf16)
                chrome.onPause = { $0.evidence.units = ($0.pauses.count == 2) == late ? bad : Array(expected.utf16) }
                XCTAssertEqual(typing.insert(token, valid: { true }), .unconfirmed, to)
                XCTAssertEqual(chrome.pauses.count, late ? 2 : 1)
                XCTAssertEqual(chrome.recipients, [pid])
            }
        }
    }

    func testUnconfirmedDispatchCannotRearmEvenWithUnchangedTextAndNewSession() throws {
        let chrome = FakeChrome()
        chrome.applies = false
        let typing = makeTyping(chrome)
        XCTAssertEqual(typing.insert(try bound(typing), valid: { true }), .unconfirmed)
        XCTAssertTrue(chrome.claimed)
        let another = makeTyping(chrome)
        XCTAssertEqual(another.insert(try bound(another), valid: { true }), .refused(.stopped))
        XCTAssertEqual(chrome.recipients, [pid])

        var attempts = 0
        let press = ImageGuidePreparedPress { attempts += 1 }
        XCTAssertTrue(press.dispatchOnce())
        XCTAssertFalse(press.dispatchOnce())
        XCTAssertEqual(attempts, 1)
    }

    func testFocusRaceAndLateCorruptionAreUnconfirmedEvenWithACompleteReceipt() throws {
        let changes: [(FakeChrome) -> Void] = [
            { $0.onDispatch = { $0.focus = $0.decoy } },
            { $0.onDispatch = { $0.posting = false } },
            { $0.onDispatch = { $0.modifiers = true } },
            { $0.onDispatch = { $0.layout = false } },
            { $0.onDispatch = { $0.secure = true } },
            { $0.onDispatch = { $0.windows = 2 } },
            { $0.onDispatch = { $0.instance = NSObject() } },
            { $0.onPause = { if $0.pauses.count == 2 { $0.field.units[34] = 88 } } },
            { $0.onPause = { if $0.pauses.count == 2 { $0.time += .seconds(2) } } },
            { $0.onPause = { if $0.pauses.count == 2 { $0.field.selection = NSRange(location: 23, length: 0) } } }
        ]
        for change in changes {
            let chrome = FakeChrome(), typing = makeTyping(chrome), token = try bound(typing)
            change(chrome)
            XCTAssertEqual(typing.insert(token, valid: { true }), .unconfirmed)
            XCTAssertEqual(chrome.recipients, [pid])
        }
    }

    // MARK: Choice of rules

    func testTextEditKeepsItsLiteralRouteEvenWhenAWriteCannotBeConfirmed() throws {
        for (text, caret, saved) in [("End", 3, false), ("Left | Right", 5, true)] {
            for fails in [false, true] {
                let chrome = FakeChrome(), editor = FakeSemanticTarget()
                editor.load(text, caret: caret, saved: saved)
                editor.failConfirmation = fails
                let typing = ImageGuideTypingTargets(textEdit: ImageGuideSemanticTyping(profiles: [.textEdit], access: editor),
                                                    chrome: makeTyping(chrome))
                guard case .bound(let token) = typing.bind(owner: pid, window: FakeSemanticTarget.bounds, scope: .caret)
                else { return XCTFail("TextEdit did not bind") }
                XCTAssertEqual(typing.insert(token, valid: { true }), fails ? .unconfirmed : .typed)
                XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
                XCTAssertEqual(editor.inserted, ["Hello from IRIS"])
                XCTAssertEqual(editor.contents.string, saved ? "Left Hello from IRIS| Right" : "EndHello from IRIS")
                XCTAssertEqual(editor.facts.selection, NSRange(location: caret + 15, length: 0))
                XCTAssertEqual(chrome.postChecks, 0)
                XCTAssertTrue(chrome.inserted.isEmpty)
            }
        }
    }

    private func otherApp() -> FakeSemanticTarget {
        let stub = FakeSemanticTarget()
        stub.bundle = "com.google.Chrome"
        stub.allowed = false
        return stub
    }

    private func targets(_ chrome: FakeChrome, _ stub: FakeSemanticTarget) -> ImageGuideTypingTargets {
        ImageGuideTypingTargets(textEdit: ImageGuideSemanticTyping(profiles: [.textEdit], access: stub),
                                chrome: makeTyping(chrome))
    }

    func testTextEditDecidesFirstAndTheTestArmNeverReachesChrome() throws {
        let stub = FakeSemanticTarget(), chrome = FakeChrome(), typing = targets(chrome, stub)
        stub.allowed = false
        XCTAssertEqual(typing.bind(owner: pid, window: bounds, scope: .caret), .refused(.consent))
        XCTAssertEqual(typing.matchedApp, "TextEdit")
        XCTAssertEqual(stub.trustChecks, 1)
        XCTAssertEqual(chrome.trustChecks, 0)

        stub.bundle = "com.google.Chrome"
        XCTAssertEqual(typing.bind(owner: pid, window: bounds, scope: .blankTest), .unsupported)
        XCTAssertNil(typing.matchedApp)
        XCTAssertEqual(chrome.trustChecks, 0)
        XCTAssertTrue(chrome.asked.isEmpty)

        guard case .bound(let token) = typing.bind(owner: pid, window: bounds, scope: .caret) else { return XCTFail() }
        XCTAssertEqual(typing.matchedApp, "Chrome test")
        XCTAssertEqual(typing.insert(token, valid: { true }), .typed)
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
        XCTAssertEqual(stub.trustChecks, 1)

        let next = FakeChrome(), again = targets(next, stub)
        guard case .bound(let old) = again.bind(owner: pid, window: bounds, scope: .caret) else { return XCTFail() }
        // A later armed bind drops the earlier Chrome binding.
        XCTAssertEqual(again.bind(owner: pid, window: bounds, scope: .blankTest), .unsupported)
        XCTAssertEqual(again.insert(old, valid: { true }), .refused(.stopped))
        guard case .bound(let released) = again.bind(owner: pid, window: bounds, scope: .caret) else { return XCTFail() }
        again.release()
        XCTAssertEqual(again.insert(released, valid: { true }), .refused(.stopped))
        XCTAssertTrue(next.inserted.isEmpty)
    }

    // MARK: Through the spoken session

    /// The real session and rules. No capture, reading, microphone or model.
    @MainActor private final class Driver: ImageGuidePillDriver {
        let typing: ImageGuideTypingTargets
        init(_ typing: ImageGuideTypingTargets) { self.typing = typing }
        let accessProblem: String? = nil
        var captured: (@MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void)?
        var read: (@MainActor (ImageGuideEvidence?) -> Void)?
        var heard: (@MainActor (ImageGuideVoiceReport) -> Void)?
        func capture(owner: Int32, valid: @escaping @MainActor () -> Bool,
                     finish: @escaping @MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void) {
            captured = finish
        }
        func recognize(_ image: CGImage, session: UUID, until limit: ContinuousClock.Instant,
                       finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool { read = finish; return true }
        func listen(until limit: ContinuousClock.Instant, report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
            heard = report
            report(.recording)
        }
        /// What a page or a model may suggest. Only ever shown.
        func answer(_ text: String, from evidence: ImageGuideEvidence) async -> String? { "Type Hello from IRIS" }
        var typingApp: String? { typing.matchedApp }
        func bindTyping(owner: Int32, window: CGRect, scope: ImageGuideTypeScope) -> ImageGuideTypeBinding {
            typing.bind(owner: owner, window: window, scope: scope)
        }
        func insertLiteral(_ token: ImageGuideTypeToken, valid: () -> Bool) -> ImageGuideTypeOutcome {
            typing.insert(token, valid: valid)
        }
        func releaseTyping() { typing.release() }
        func silence() {}
        func cancelRead(_ session: UUID) {}
    }

    /// One session up to the final transcript. Returns the last stage shown.
    private func speak(_ words: String, to chrome: FakeChrome,
                       beforeSpeech: (FakeChrome) -> Void = { _ in }) async throws -> ImageGuidePillSession.Stage? {
        let driver = Driver(targets(chrome, otherApp())), session = ImageGuidePillSession(driver: driver)
        var last: ImageGuidePillSession.Stage?
        let settled = expectation(description: words)
        let history = chrome.inserted
        let source = ScriptedGlobe()
        var fire: (@MainActor () -> Void)?
        let globe = ImageGuideGlobe(source: source, usable: { true }, delay: { fire = $0 })
        globe.show = { [unowned globe] in
            session.start(owner: self.pid, validSurface: { globe.check() }, update: {
                last = $0
                if $0.expanded { settled.fulfill() }
            }, close: {})
        }
        globe.turnOn()
        defer { globe.turnOff() }
        source.flags = .maskSecondaryFn
        source.report?(.down(alone: true))
        XCTAssertNil(driver.captured)
        fire?()
        source.flags = []
        source.report?(.up)
        XCTAssertNotNil(driver.captured)
        let image = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        driver.captured?(.success(ImageGuidePillShot(image: image, bounds: bounds)))
        // The page itself shows the command. It must not count as one.
        driver.read?(ImageGuideEvidence.reduce(count: 1) { _ in ("Type Hello from IRIS", 1) })
        XCTAssertEqual(chrome.inserted, history, "Capture and OCR must leave every previous post untouched")
        beforeSpeech(chrome)
        let final = try XCTUnwrap(driver.heard)
        final(.heard(words))
        if ImageGuideTypeCommand.matches(words) { final(.heard(words)) }
        await fulfillment(of: [settled], timeout: 2)
        session.cancel()
        return last
    }

    func testOnlyTheExactSpokenCommandTypesAndRefusalsAreHonest() async throws {
        let page = FakeChrome()
        let typed = try await speak("Type Hello from IRIS", to: page)
        XCTAssertEqual(typed, .answer("Typed “Hello from IRIS”."))
        XCTAssertEqual(page.inserted, ["Hello from IRIS"])
        let repeated = try await speak("Type Hello from IRIS", to: page)
        XCTAssertEqual(repeated, .message("I couldn't verify the text and insertion point. Nothing was typed."))
        XCTAssertEqual(page.inserted.count, 1)

        let asked = FakeChrome()
        let answer = try await speak("What does the page say?", to: asked)
        XCTAssertEqual(answer, .answer("Type Hello from IRIS")) // shown, not done
        XCTAssertEqual(asked.textReads, 0)
        XCTAssertTrue(asked.inserted.isEmpty)

        let refusals: [(String, (FakeChrome) -> Void)] = [
            ("I can only type into a TextEdit document.", { $0.launch = ["/browser"] }),
            ("I can only type into a TextEdit document.", { $0.genuine = false }),
            ("Chrome AX check failed.", { $0.allowed = false }),
            ("I won't type into that field.", { $0.focus = $0.password }),
            ("Place the insertion point in an editable Chrome test document.", { $0.focus = $0.address }),
            ("Place the insertion point in an editable Chrome test document.", { $0.web.address = "https://example.com/" })
        ]
        for (message, change) in refusals {
            let chrome = FakeChrome()
            change(chrome)
            let stage = try await speak("Type Hello from IRIS", to: chrome)
            XCTAssertEqual(stage, .message(message))
            XCTAssertTrue(chrome.inserted.isEmpty, message)
        }
        let drifting = FakeChrome()
        let changed = try await speak("Type Hello from IRIS", to: drifting, beforeSpeech: { $0.reload() })
        XCTAssertEqual(changed, .message("Chrome test changed. Nothing was typed."))
        XCTAssertTrue(drifting.inserted.isEmpty)
    }

    func testSpokenRefusalAndPostedUnconfirmedAreDistinctAndNeverRetried() async throws {
        let chrome = FakeChrome()
        chrome.applies = false
        let first = try await speak("Type Hello from IRIS", to: chrome)
        XCTAssertEqual(first, .message("I couldn't confirm the typing. It was not retried."))
        let second = try await speak("Type Hello from IRIS", to: chrome)
        XCTAssertEqual(second, .message("Stopped. Nothing was typed."))
        XCTAssertEqual(chrome.recipients, [pid])
        let denied = FakeChrome()
        denied.posting = false
        let result = try await speak("Type Hello from IRIS", to: denied)
        XCTAssertEqual(result, .message("Post Event check failed."))
        XCTAssertTrue(denied.recipients.isEmpty)
    }

    // MARK: Fixed values

    /// Reads this checkout only. The proof's own files are the reference.
    func testTheGreetingFixtureIsPinnedAndUsesOnlyTheBaselineLaunch() throws {
        let proof = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ChromiumProof")
        func source(_ path: String) throws -> String {
            try String(contentsOf: proof.appendingPathComponent(path), encoding: .utf8)
        }
        let file = proof.deletingLastPathComponent().appendingPathComponent("Fixture/greeting.html")
        let bytes = try Data(contentsOf: file)
        XCTAssertTrue(ImageGuideChromeFixture.exact(Array(bytes)))
        XCTAssertFalse(ImageGuideChromeFixture.exact(Array(bytes.dropLast()) + [0]))
        let page = String(decoding: bytes, as: UTF8.self)
        XCTAssertEqual(page.components(separatedBy: "id=\"" + ImageGuideChromeFixture.fieldID + "\"").count, 2)
        XCTAssertEqual(page.components(separatedBy: ">" + original + "</textarea>").count, 3) // probe and decoy
        for required in ["const payload = 'Hello from IRIS'", "const at = 9;", "iris-m11-greeting-1",
                         "event.isTrusted", "event.target !== field", "event.data !== payload",
                         "event.inputType !== 'insertText'", "event.isComposing", "event.repeat",
                         "note('keydown')", "note('before')", "note('input')", "default-src 'none'", "form-action 'none'"] {
            XCTAssertTrue(page.contains(required), required)
        }
        for route in ["<form", "<iframe", "http:", "https:", "fetch(", ".submit("] { XCTAssertFalse(page.contains(route), route) }
        let gate = try source("Sources/ChromiumProofCore/LaunchGate.swift")
        XCTAssertTrue(gate.contains("\"" + ImageGuideChromeFixture.runPrefix + "\""))
        for argument in FakeChrome.launch.dropFirst(2).dropLast() { XCTAssertTrue(gate.contains("\"" + argument + "\""), argument) }
        XCTAssertTrue(gate.contains("\"--user-data-dir=\\(run)/profile\""))
        XCTAssertTrue(gate.contains("\"file://\\(run)/probe.html\""))
    }

    /// Evaluate only the local, hash-pinned receipt script against plain
    /// objects. No browser, DOM, keyboard or native event is involved.
    func testFixtureScriptAndVerifierAgreeOnTheOnlySuccessfulSequence() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixture/greeting.html")
        let bytes = try Data(contentsOf: file)
        guard ImageGuideChromeFixture.exact(Array(bytes)) else { return XCTFail("Fixture digest changed") }
        let html = String(decoding: bytes, as: UTF8.self)
        let script = try XCTUnwrap(html.components(separatedBy: "<script>").last?.components(separatedBy: "</script>").first)
        let mock = """
        const callbacks = {}, evidence = {}, field = {
            value: 'Synthetic probe text',
            focus() { document.activeElement = this; },
            setSelectionRange(a,b) { this.selectionStart = a; this.selectionEnd = b; }
        };
        const document = {
            getElementById(id) { return id === 'iris-m11-probe-field' ? field : evidence; },
            addEventListener(name, callback) { callbacks[name] = callback; }
        };
        const window = document;
        const record = {target: field, isTrusted: true, inputType: 'insertText', data: 'Hello from IRIS'};
        """
        for change in ["", "record.isTrusted = false", "record.target = evidence", "record.repeat = true",
                       "record.isComposing = true", "record.data = 'wrong'", "record.inputType = 'insertCompositionText'",
                       "callbacks.keydown(record)", "callbacks.beforeinput(record)"] {
            let context = try XCTUnwrap(JSContext())
            context.evaluateScript(mock)
            context.evaluateScript(script)
            XCTAssertEqual(context.evaluateScript("callbacks.load(); evidence.value")?.toString(),
                           ImageGuideChromeFixture.pristine)
            let result = context.evaluateScript("""
            \(change);
            callbacks.keydown(record);
            callbacks.beforeinput(record);
            field.value = 'SyntheticHello from IRIS probe text';
            field.setSelectionRange(24, 24);
            callbacks.input(record);
            evidence.value;
            """)
            XCTAssertNil(context.exception)
            let line = try XCTUnwrap(result?.toString())
            XCTAssertEqual(line == ImageGuideChromeFixture.delivered, change.isEmpty, change)
        }
    }

    /// Only that the text is a valid requirement. No code is looked up or checked.
    func testTheSigningRequirementCompiles() {
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(ImageGuideChromeFixture.signingRequirement as CFString,
                                                      SecCSFlags(), &requirement), errSecSuccess)
        XCTAssertNotNil(requirement)
    }

    func testLaunchArgumentsAreDecodedWithoutTheEnvironment() {
        func block(_ count: UInt8, _ words: [String]) -> [UInt8] {
            var bytes: [UInt8] = [count, 0, 0, 0] + Array("/browser".utf8) + [0, 0, 0, 0]
            for word in words { bytes += Array(word.utf8) + [0] }
            return bytes
        }
        let decode = ImageGuideChromeFixture.arguments
        XCTAssertEqual(decode(block(2, ["/browser", "--one", "SECRET=1"])), ["/browser", "--one"])
        let endless: [UInt8] = [255, 255, 255, 255] + Array("/browser".utf8) + [0]
        let malformed: [[UInt8]] = [block(3, ["/browser", "--one"]), block(0, ["/browser"]), [1, 0, 0, 0], [], endless]
        for bytes in malformed { XCTAssertNil(decode(bytes)) }
    }
}

/// Synthetic metadata, scripted answers and source boundaries only. Never call
/// the live preflights or look up the identity of the test runner.
@MainActor final class ImageGuideAccessDiagnosticTests: XCTestCase {
    private typealias Report = ImageGuideAccessDiagnostic
    private typealias Status = Report.Status

    private var emitter: ImageGuideEmitter {
        ImageGuideEmitter(bundleID: "example.IRIS", pid: 42, path: "/Test/IRIS.app/Contents/MacOS/IRIS",
                          info: [kSecCodeInfoIdentifier as String: "example.signing",
                                 kSecCodeInfoTeamIdentifier as String: "TEST123",
                                 kSecCodeInfoSignerInfoSKID as String: Data([0x01, 0xfe, 0x28]),
                                 kSecCodeInfoEntitlementsDict as String: ["com.apple.security.app-sandbox": false]],
                          requirement: "identifier \"example.signing\"")
    }

    func testEveryGrantCombinationReadsBothChecksAndNeverTouchesTheFixture() {
        let cases: [(Bool, Bool, Status, Status, String)] = [
            (false, false, .missing, .missing, "Chrome AX and Post Event not granted."),
            (false, true, .missing, .granted, "Chrome AX not granted."),
            (true, false, .granted, .missing, "Post Event not granted."),
            (true, true, .granted, .granted, "Chrome AX and Post Event granted.")
        ]
        for (ax, post, expectedAX, expectedPost, summary) in cases {
            let chrome = FakeChrome()
            chrome.allowed = ax
            chrome.posting = post
            chrome.claimed = true
            var calls: [String] = []
            let result = Report.read(ax: { target in
                calls.append(target.bundleIdentifier)
                return target == .chrome ? chrome.trusted() : false
            }, post: {
                calls.append("post")
                return chrome.mayPost()
            }, emitter: {
                calls.append("identity")
                return self.emitter
            })
            XCTAssertEqual(calls, ["com.google.Chrome", "post", "com.apple.TextEdit", "identity"])
            XCTAssertEqual(chrome.trustChecks, 1)
            XCTAssertEqual(chrome.postChecks, 1)
            XCTAssertEqual(result.chromeAX, expectedAX)
            XCTAssertEqual(result.postEvent, expectedPost)
            XCTAssertEqual(result.textEditAX, .missing)
            XCTAssertEqual(result.summary, summary)
            XCTAssertEqual(result.emitter, emitter)
            XCTAssertTrue(chrome.asked.isEmpty)
            XCTAssertTrue(chrome.recipients.isEmpty)
            XCTAssertTrue(chrome.inserted.isEmpty)
            XCTAssertTrue(chrome.claimed)
        }
    }

    func testUnavailableAndThrownResultsAreLocalAndCannotBecomeGrants() {
        enum Failure: Error { case unavailable }
        let cases: [(Bool?, Bool?, String)] = [
            (nil, true, "Chrome AX unknown."),
            (nil, false, "Chrome AX unknown. Post Event not granted."),
            (nil, nil, "Chrome AX and Post Event unknown."),
            (true, nil, "Post Event unknown."),
            (false, nil, "Chrome AX not granted. Post Event unknown.")
        ]
        for (ax, posting, message) in cases {
            let result = Report.read(ax: { target in
                if target == .textEdit { return true }
                guard let ax else { throw Failure.unavailable }
                return ax
            }, post: {
                guard let posting else { throw Failure.unavailable }
                return posting
            }, emitter: { self.emitter })
            XCTAssertEqual(result.summary, message)
            XCTAssertEqual(result.textEditAX, .granted)
            XCTAssertLessThanOrEqual(result.summary.count, 45)
            XCTAssertEqual(result.emitter, emitter)
        }
        let unavailable = Report.read(ax: { _ in nil }, post: { true }, emitter: { self.emitter })
        XCTAssertEqual(unavailable.chromeAX, .unknown)
        XCTAssertEqual(unavailable.textEditAX, .unknown)
        XCTAssertEqual(unavailable.postEvent, .granted)
    }

    func testIdentityComesFromTheEmitterAndSurvivesMissingPermission() {
        let report = Report.read(ax: { _ in false }, post: { false }, emitter: { self.emitter })
        let identity = report.emitter
        XCTAssertEqual(identity.bundleID, "example.IRIS")
        XCTAssertEqual(identity.pid, 42)
        XCTAssertEqual(identity.path, "/Test/IRIS.app/Contents/MacOS/IRIS")
        XCTAssertEqual(identity.signingID, "example.signing")
        XCTAssertEqual(identity.teamID, "TEST123")
        XCTAssertEqual(identity.requirement, "identifier \"example.signing\"")
        XCTAssertEqual(identity.sandboxEntitlement, "False")
        XCTAssertEqual(identity.signer, "Key ID 01fe28")
        let other = Report.read(ax: { _ in true }, post: { true }, emitter: { self.emitter })
        XCTAssertEqual(identity, other.emitter)
    }

    func testMissingSigningDataAndAdHocEvidenceStayExplicitEvenWithGrants() {
        let report = Report.read(ax: { _ in true }, post: { true }, emitter: {
            ImageGuideEmitter(bundleID: nil, pid: 45, path: nil, info: nil, requirement: nil)
        })
        XCTAssertEqual(report.emitter.pid, 45)
        XCTAssertNil(report.emitter.signer)
        XCTAssertNil(report.emitter.signingID)
        XCTAssertNil(report.emitter.teamID)
        XCTAssertNil(report.emitter.requirement)
        XCTAssertNil(report.emitter.path)
        XCTAssertNil(report.emitter.bundleID)
        XCTAssertNil(report.emitter.sandboxEntitlement)
        for (entitlements, status) in [(["com.apple.security.app-sandbox": true], "True"), ([:], "Absent")] {
            let adHoc = ImageGuideEmitter(bundleID: nil, pid: 46, path: nil, info: [
                kSecCodeInfoFlags as String: NSNumber(value: SecCodeSignatureFlags.adhoc.rawValue),
                kSecCodeInfoEntitlementsDict as String: entitlements
            ], requirement: nil)
            XCTAssertEqual(adHoc.signer, "Ad hoc")
            XCTAssertNil(adHoc.teamID)
            XCTAssertEqual(adHoc.sandboxEntitlement, status)
        }
    }

    func testOnlyTheExplicitButtonReadsTheReportAndNoActionOrPromptIsReachable() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/IRIS/ImageGuide")
        func source(_ file: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
        }
        let app = try source("ImageGuideApp.swift")
        let chrome = try source("ImageGuideChromeFixture.swift")
        let button = try XCTUnwrap(app.components(separatedBy: "private struct ImageGuideAccessButton: View {")
            .last?.components(separatedBy: "/// One-time voice setup").first)
        let checks = try XCTUnwrap(chrome.components(separatedBy: "// MARK: - Read-only access checks")
            .last?.components(separatedBy: "// MARK: - Provider surface").first)
        XCTAssertTrue(button.contains("Button(\"Check Typing Access\") { report = ImageGuideAccessDiagnostic.current() }"))
        XCTAssertTrue(button.contains("ScrollView {"))
        XCTAssertFalse(button.contains("lineLimit("))
        XCTAssertTrue(checks.contains("[key(kAXTrustedCheckOptionTargetBundleIdentifier): target.bundleIdentifier as CFString]"))
        XCTAssertTrue(checks.contains("guard #available(macOS 27.3, *) else { return nil }"))
        for required in ["CGPreflightPostEventAccess()", "AXIsProcessTrustedWithOptions(options)",
                         "SecCodeCopySelf(", "proc_pidpath(pid,", "let pid = getpid()", "SecCodeCopyDesignatedRequirement("] {
            XCTAssertEqual(checks.components(separatedBy: required).count, 2, required)
        }
        for file in try FileManager.default.contentsOfDirectory(atPath: root.path) where file.hasSuffix(".swift") {
            let contents = try source(file)
            let uses = contents.components(separatedBy: "ImageGuideAccessDiagnostic.current(").count - 1
            XCTAssertEqual(uses, file == "ImageGuideApp.swift" ? 1 : 0, file)
            // The only other reference is the read closure for explicit confirmation.
            XCTAssertEqual(contents.components(separatedBy: "ImageGuideAccessDiagnostic.current").count - 1,
                           file == "ImageGuideApp.swift" ? 2 : 0, file)
            if file != "ImageGuideApp.swift" {
                XCTAssertFalse(contents.contains("ImageGuidePostEventRequest"), file)
            }
        }
        for forbidden in ["AXUIElement", "kAXTrustedCheckOptionPrompt", "AXIsProcessTrusted()", "CGRequest",
                          "requestAccess", "requestAuthorization", "CGEvent", "postToPid", "prepareGreeting",
                          "dispatchOnce", "checkFixture", "ImageGuideChromeLive", "ImageGuideNativeKeyboard",
                          "ImageGuideChromeTyping", "ImageGuideTypingTargets", "ImageGuidePill", "ImageGuideVoice",
                          "ImageGuideCapture", "NSWorkspace", "NSRunningApplication", "Pasteboard", "UserDefaults",
                          "FileManager", "open(", "write(", "Logger", "print(", ".onAppear", ".onReceive", ".task"] {
            XCTAssertFalse((button + checks).contains(forbidden), forbidden)
        }
    }

    func testPostEventRequestIsWiredOnlyToSeparateInformedControls() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appendingPathComponent("Sources/IRIS/ImageGuide/ImageGuideApp.swift"),
                             encoding: .utf8)
        for single in ["@StateObject private var postEvent = ImageGuidePostEventRequest(",
                       "Button(\"Request Post Event Access…\") { postEvent.begin(for: result) }", "postEvent.begin(",
                       "Button(\"Cancel\", role: .cancel) { postEvent.cancel() }", ".onDisappear { postEvent.cancel() }",
                       "Button(\"Confirm Post Event Request\") {", "postEvent.confirm(", "_ = request()", "request()"] {
            XCTAssertEqual(app.components(separatedBy: single).count - 1, 1, single)
        }
        let confirmation = try XCTUnwrap(app.components(separatedBy: "case .confirming:").last?
            .components(separatedBy: "case .checking:").first)
        for required in ["IRIS process", "synthesize input events beyond Chrome", "targeted Accessibility",
                         "scope is unclear", "full-Mac override", "Do not approve", "postEvent.confirm()"] {
            XCTAssertTrue(confirmation.contains(required), required)
        }
        let confirm = try XCTUnwrap(confirmation.range(of: "Button(\"Confirm Post Event Request\") {"))
        XCTAssertTrue(confirmation[confirm.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            .hasPrefix("if let refreshed = postEvent.confirm() { result = refreshed }"))
        XCTAssertFalse(confirmation.contains("keyboardShortcut"))
        XCTAssertTrue(app.contains("quit and reopen IRIS yourself and recheck"))
    }
}

/// Only scripted reports and a Boolean stub. No live permission APIs.
@MainActor final class ImageGuidePostEventRequestTests: XCTestCase {
    private typealias Request = ImageGuidePostEventRequest
    private typealias Report = ImageGuideAccessDiagnostic
    private let identity = ImageGuideEmitter(bundleID: "test.IRIS", pid: 51, path: "/Test/IRIS",
                                             info: nil, requirement: nil)

    private func snapshot(chrome: Bool? = true, post: Bool? = false) -> Report {
        Report.read(ax: { $0 == .chrome ? chrome : true }, post: { post }, emitter: { self.identity })
    }

    func testCreatingCheckingReviewingAndCancellingCannotAsk() {
        let action = Request(read: { XCTFail("Unexpected refresh"); return self.snapshot() },
                             request: { XCTFail("Unexpected prompt"); return true })
        for _ in 0..<2 {
            let report = snapshot()
            XCTAssertTrue(action.canBegin(for: report))
            XCTAssertNil(action.confirm())
            action.begin(for: report)
            XCTAssertEqual(action.phase, .confirming)
            XCTAssertFalse(action.canBegin(for: report))
            action.cancel()
            XCTAssertEqual(action.phase, .idle)
            XCTAssertNil(action.confirm())
        }
    }

    func testGrantedUnknownOrMissingPrerequisiteBlocksBothClicks() {
        for blocked in [snapshot(post: true), snapshot(post: nil), snapshot(chrome: false), snapshot(chrome: nil)] {
            var reads = 0
            let action = Request(read: { reads += 1; return blocked },
                                 request: { XCTFail("Must not prompt"); return false })
            XCTAssertFalse(action.canBegin(for: blocked))
            action.begin(for: blocked)
            XCTAssertNil(action.confirm())
            XCTAssertEqual(reads, 0)

            // The previously missing preflight or the targeted grant changed during review.
            action.begin(for: snapshot())
            XCTAssertEqual(action.confirm(), blocked)
            XCTAssertEqual(action.phase, .idle)
            XCTAssertNil(action.confirm())
            XCTAssertEqual(reads, 1)
        }
    }

    func testRequestReturnCannotOverrideIndependentGrantedDeniedOrUnknownReport() throws {
        for answer in [true, false] {
            for after in [true, false, nil] as [Bool?] {
                let chrome = FakeChrome()
                var calls: [String] = []
                var post: Bool? = false
                let action = Request(read: {
                    Report.read(ax: { target in
                        calls.append(target.bundleIdentifier)
                        return target == .chrome ? chrome.trusted() : false
                    }, post: {
                        calls.append("post")
                        return post
                    }, emitter: {
                        calls.append("identity")
                        return self.identity
                    })
                }, request: {
                    calls.append("request")
                    post = after
                    return answer
                })
                action.begin(for: snapshot())
                XCTAssertTrue(calls.isEmpty)
                let report = try XCTUnwrap(action.confirm())
                let checks = ["com.google.Chrome", "post", "com.apple.TextEdit", "identity"]
                XCTAssertEqual(calls, checks + ["request"] + checks)
                XCTAssertEqual(report.postEvent, snapshot(post: after).postEvent)
                XCTAssertEqual(report.chromeAX, .granted)
                XCTAssertEqual(report.textEditAX, .missing)
                XCTAssertEqual(report.emitter, identity)
                XCTAssertEqual(action.phase, .requested)
                XCTAssertTrue(chrome.asked.isEmpty)
                XCTAssertEqual(chrome.looks, 0)
                XCTAssertEqual(chrome.textReads, 0)
                XCTAssertFalse(chrome.claimed)
                XCTAssertTrue(chrome.recipients.isEmpty)
                XCTAssertTrue(chrome.inserted.isEmpty)
            }
        }
    }

    func testReentryAndReopeningCannotRepeatEvenWhenNothingChanges() {
        let missing = snapshot()
        var requests = 0, reads = 0
        var reenter: (() -> Void)?
        let action = Request(read: {
            reads += 1
            reenter?()
            return missing
        }, request: {
            requests += 1
            reenter?()
            return false
        })
        reenter = { [unowned action] in
            action.cancel()
            action.begin(for: missing)
            XCTAssertNil(action.confirm())
        }
        action.begin(for: missing)
        XCTAssertEqual(action.confirm(), missing)
        reenter?()
        XCTAssertFalse(action.canBegin(for: missing))
        XCTAssertEqual(action.phase, .requested)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(reads, 2)
    }
}
