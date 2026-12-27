// Frozen M11 policy for the original injected fixture tests only.
// Neither a live AX provider nor a native keyboard is available to this target.
import AppKit
import CryptoKit
@testable import IRIS

// MARK: - The one page

/// The only Chrome target: the pinned synthetic greeting page, opened by a
/// person in a disposable profile. No website and no regular profile matches.
/// The comparator's Unicode test page is deliberately excluded.
enum ImageGuideChromeFixture {
    static let bundleIdentifier = "com.google.Chrome"
    /// Developer ID and Google's team. Not recorded by the proof, so the owner
    /// compares it with the installed copy first. A wrong value only refuses.
    static let signingRequirement = "anchor apple generic and identifier \"com.google.Chrome\""
        + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        + " and certificate leaf[subject.OU] = \"EQHXZ8M8AV\""
    /// Fixed name for pill messages.
    static let name = "Chrome test"
    static let fieldID = "iris-m11-probe-field"
    /// The whole text before the insertion. A page already typed into refuses.
    static let text = "Synthetic probe text"
    static let caret = 9
    static let end = caret + ImageGuideTypeCommand.greeting.rawValue.utf16.count
    static let after = "Synthetic" + ImageGuideTypeCommand.greeting.rawValue + " probe text"
    static let evidenceID = "iris-m11-delivery-evidence"
    static let pristine = "iris-m11-greeting-1 keydown=0 before=0 input=0 other=0 untrusted=0 type=none data=none"
        + " value=start caret=9-9 focus=field"
    static let delivered = "iris-m11-greeting-1 keydown=1 before=1 input=1 other=0 untrusted=0 type=insertText data=match"
        + " value=match caret=24-24 focus=field"
    static let byteCount = 3336
    static func exact(_ bytes: [UInt8]) -> Bool {
        bytes.count == byteCount && SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            == "5d62b19a3047a8ec5f9c01d58bbe51009ac4a99b94fad054e4af197eca77710f"
    }
    static let runPrefix = "/private/tmp/iris-m11-chromium."

    /// The page address, only if every argument after the executable is the proven
    /// baseline launch. Nothing may be missing, extra or repeated.
    static func page(launchedWith arguments: [String]) -> String? {
        let option = "--user-data-dir=", profile = "/profile"
        let folders = arguments.filter { $0.hasPrefix(option) }
        guard folders.count == 1, folders[0].hasSuffix(profile) else { return nil }
        let run = String(folders[0].dropFirst(option.count).dropLast(profile.count))
        guard run.hasPrefix(runPrefix) else { return nil }
        let suffix = run.utf8.dropFirst(runPrefix.utf8.count)
        guard suffix.count == 8,
              suffix.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
        else { return nil }
        let page = "file://" + run + "/greeting.html"
        let expected = [option + run + profile, "--no-first-run", "--no-default-browser-check",
                        "--disable-extensions", "--disable-sync", "--disable-background-networking",
                        "--disable-component-update", "--use-mock-keychain", page]
        return arguments.dropFirst().sorted() == expected.sorted() ? page : nil
    }

    /// Decodes KERN_PROCARGS2: a count, the executable path, zero padding, then
    /// that many arguments. The environment follows them and is never decoded.
    static func arguments(in bytes: [UInt8]) -> [String]? {
        guard bytes.count > 4 else { return nil }
        let count = bytes[0..<4].reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard (1...64).contains(count) else { return nil }
        guard var index = bytes[4...].firstIndex(of: 0) else { return nil }
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var found: [String] = []
        for _ in 0..<count {
            guard index < bytes.count, let end = bytes[index...].firstIndex(of: 0),
                  let argument = String(bytes: bytes[index..<end], encoding: .utf8) else { return nil }
            found.append(argument)
            index = end + 1
        }
        return found
    }
}

enum ImageGuideChromeMark { case fieldID, pageAddress }

@MainActor protocol M11FixtureAccess: ImageGuideChromeReading {
    func arguments(_ pid: pid_t) -> [String]?
    func matches(_ source: AnyObject, _ mark: ImageGuideChromeMark, _ expected: String) -> ImageGuideChromeReply<Bool>
    func children(_ node: AnyObject, limit: Int) -> ImageGuideChromeReply<[AnyObject]>
    func checkFixture(_ page: String, claim: Bool) -> Bool
}

@MainActor protocol M11Keyboard: ImageGuideKeyboardState {
    func prepareGreeting(for pid: pid_t) -> ImageGuidePreparedPress?
}

extension M11FixtureTyping: ImageGuideChromeTarget {
    func insert(_ token: ImageGuideTypeToken, literal: ImageGuideChromeLiteral?, valid: () -> Bool) -> ImageGuideTypeOutcome {
        guard literal == nil else { return .refused(.stopped) }
        return insert(token, valid: valid)
    }
}

// MARK: - Rules

@MainActor final class M11FixtureTyping {
    private typealias Fixture = ImageGuideChromeFixture
    private struct Spot {
        let window: AnyObject
        let web: AnyObject
        let element: AnyObject
        let evidence: AnyObject
        let characters: Int
        let caret: Int
    }

    private struct Bound {
        let token: ImageGuideTypeToken
        let pid: pid_t
        let process: NSObject
        let page: String
        let bounds: CGRect
        let spot: Spot
        let expires: ContinuousClock.Instant
    }

    static let wakeWaits: [TimeInterval] = [0.1, 0.25, 0.4]
    static let settleWaits: [TimeInterval] = [0.05, 0.1, 0.2, 0.4]
    static let stabilityWait: TimeInterval = 0.3
    static let maximumClimb = 40
    static let maximumNodes = 200

    private let access: any M11FixtureAccess
    private let keyboard: any M11Keyboard
    private let now: () -> ContinuousClock.Instant
    private var bound: Bound?
    private(set) var matchedApp: String?

    init(access: any M11FixtureAccess, keyboard: any M11Keyboard,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.access = access
        self.keyboard = keyboard
        self.now = now
    }

    func release() {
        bound = nil
        matchedApp = nil
    }

    private func launch(_ pid: pid_t) -> (page: String, process: NSObject)? {
        guard pid > 1, pid != getpid(), let app = access.foreground(pid), app.regular,
              app.bundleIdentifier == Fixture.bundleIdentifier, access.copies() == 1,
              access.signed(pid), let arguments = access.arguments(pid),
              let page = Fixture.page(launchedWith: arguments),
              access.checkFixture(page, claim: false) else { return nil }
        return (page, app.instance)
    }

    func bind(owner: pid_t, window bounds: CGRect) -> ImageGuideTypeBinding {
        release()
        let limit = now() + .seconds(1)
        guard let launch = launch(owner) else { return .unsupported }
        matchedApp = Fixture.name
        do {
            try permissions()
            try inputSafe()
            guard now() < limit, let app = access.application(owner) else { throw ImageGuideTypeRefusal.failed }
            let spot = try field(in: app, page: launch.page, bounds: bounds, until: limit, cold: true)
            guard spot.characters == Fixture.text.utf16.count, spot.caret == Fixture.caret
            else { throw ImageGuideTypeRefusal.unverifiable }
            let target = Bound(token: ImageGuideTypeToken(), pid: owner, process: launch.process,
                               page: launch.page, bounds: bounds, spot: spot, expires: now() + .seconds(25))
            // Stable focus across the walk. No field or receipt value is read for Q&A.
            _ = try recheck(target, until: limit, pristine: true)
            bound = target
            return .bound(target.token)
        } catch { return .refused(error as? ImageGuideTypeRefusal ?? .failed) }
    }

    private func permissions() throws {
        guard access.trusted() else { throw ImageGuideTypeRefusal.chromeAX }
        guard keyboard.mayPost() else { throw ImageGuideTypeRefusal.postEvent }
    }

    private func inputSafe() throws {
        guard !keyboard.secureInput() else { throw ImageGuideTypeRefusal.secure }
        guard keyboard.plainLayout() else { throw ImageGuideTypeRefusal.stopped }
    }

    // Fn may still be physically held at bind. It must be up for the command.
    private func keyboardReady() throws {
        try inputSafe()
        guard !keyboard.modifiersDown() else { throw ImageGuideTypeRefusal.stopped }
    }

    func insert(_ token: ImageGuideTypeToken, valid: () -> Bool) -> ImageGuideTypeOutcome {
        guard let bound, bound.token == token else { return .refused(.stopped) }
        self.bound = nil
        let limit = min(bound.expires, now() + .seconds(1))
        let press: ImageGuidePreparedPress
        do {
            guard valid(), now() < limit else { throw ImageGuideTypeRefusal.stopped }
            try keyboardReady()
            try verifyBefore(bound, until: limit, valid: valid)
            guard valid(), now() < limit else { throw ImageGuideTypeRefusal.stopped }
            guard let prepared = keyboard.prepareGreeting(for: bound.pid),
                  access.checkFixture(bound.page, claim: true) else { throw ImageGuideTypeRefusal.stopped }
            press = prepared
            // After event construction and exclusive claim, repeat the entire proof.
            try verifyBefore(bound, until: limit, valid: valid)
            try permissions()
            try keyboardReady()
            guard valid(), now() < limit else { throw ImageGuideTypeRefusal.stopped }
        } catch { return .refused(error as? ImageGuideTypeRefusal ?? .failed) }

        // The PID is the finest native target. Focus can still change before
        // Chrome processes the key. From this point there are only observations.
        let deadline = now() + .seconds(2)
        guard press.dispatchOnce() else { return .refused(.stopped) }
        return confirms(bound, until: deadline, valid: valid) ? .typed : .unconfirmed
    }

    private func verifyBefore(_ bound: Bound, until limit: ContinuousClock.Instant, valid: () -> Bool) throws {
        let spot = try recheck(bound, until: limit, pristine: true)
        guard valid() else { throw ImageGuideTypeRefusal.stopped }
        guard matches(spot, text: Fixture.text, receipt: Fixture.pristine) else {
            throw ImageGuideTypeRefusal.unverifiable
        }
        _ = try recheck(bound, until: limit, pristine: true)
    }

    private func matches(_ spot: Spot, text: String, receipt: String) -> Bool {
        spot.characters == text.utf16.count && access.units(spot.element) == Array(text.utf16)
            && access.units(spot.evidence) == Array(receipt.utf16)
    }

    /// Only the exact untouched state may still be pending. A bad receipt,
    /// changed target or intermediate mismatch ends verification immediately.
    private func confirms(_ bound: Bound, until limit: ContinuousClock.Instant, valid: () -> Bool) -> Bool {
        func sample() throws -> Bool {
            guard valid(), now() < limit else { throw ImageGuideTypeRefusal.stopped }
            try keyboardReady()
            let spot = try recheck(bound, until: limit, pristine: false)
            let ready = spot.caret == Fixture.end && matches(spot, text: Fixture.after, receipt: Fixture.delivered)
            guard ready || (spot.caret == Fixture.caret && matches(spot, text: Fixture.text, receipt: Fixture.pristine))
            else { throw ImageGuideTypeRefusal.unverifiable }
            let again = try recheck(bound, until: limit, pristine: false)
            guard again.caret == spot.caret, again.characters == spot.characters, valid(), now() < limit
            else { throw ImageGuideTypeRefusal.changed }
            return ready
        }
        do {
            for wait in Self.settleWaits {
                guard valid(), now() + .seconds(wait) < limit else { return false }
                access.pause(wait)
                if try sample() {
                    guard now() + .seconds(Self.stabilityWait) < limit else { return false }
                    access.pause(Self.stabilityWait)
                    return try sample()
                }
            }
        } catch { return false }
        return false
    }

    private func recheck(_ bound: Bound, until limit: ContinuousClock.Instant, pristine: Bool) throws -> Spot {
        guard now() < limit else { throw ImageGuideTypeRefusal.failed }
        guard let current = launch(bound.pid), current.page == bound.page,
              current.process.isEqual(bound.process) else { throw ImageGuideTypeRefusal.target }
        try permissions()
        guard now() < limit, let app = access.application(bound.pid) else { throw ImageGuideTypeRefusal.failed }
        let spot = try field(in: app, page: bound.page, bounds: bound.bounds, until: limit)
        guard access.same(spot.window, bound.spot.window), access.same(spot.web, bound.spot.web),
              access.same(spot.element, bound.spot.element), access.same(spot.evidence, bound.spot.evidence),
              !pristine || (spot.characters == bound.spot.characters && spot.caret == bound.spot.caret)
        else { throw ImageGuideTypeRefusal.changed }
        return spot
    }

    private func unprotected(_ element: AnyObject) throws {
        if try optional(access.text(element, .subrole)) == kAXSecureTextFieldSubrole { throw ImageGuideTypeRefusal.secure }
        if try optional(access.flag(element, .protected)) == true { throw ImageGuideTypeRefusal.secure }
    }

    /// Only an absent focus at initial bind may warm up. Never wait out a
    /// wrong target, an AX failure or any change after binding.
    private func field(in app: AnyObject, page: String, bounds: CGRect,
                       until limit: ContinuousClock.Instant, cold: Bool = false) throws -> Spot {
        let window = try need(access.link(app, .focusedWindow), or: .context)
        var focus = access.link(app, .focusedElement)
        if cold, case .missing = focus {
            access.wake(app)
            for wait in Self.wakeWaits {
                guard now() + .seconds(wait) < limit else { throw ImageGuideTypeRefusal.failed }
                access.pause(wait)
                guard try need(access.flag(app, .frontmost), or: .context) else { throw ImageGuideTypeRefusal.context }
                focus = access.link(app, .focusedElement)
                if case .missing = focus { continue }
                break
            }
        }
        let element = try need(focus, or: .context)
        guard !access.same(element, window) else { throw ImageGuideTypeRefusal.context }
        try unprotected(element)
        guard try need(access.text(element, .role), or: .role) == kAXTextAreaRole,
              try need(access.matches(element, .fieldID, Fixture.fieldID), or: .role) else {
            throw ImageGuideTypeRefusal.role
        }
        let host = try need(access.link(element, .window), or: .context)
        guard access.same(host, window) else { throw ImageGuideTypeRefusal.context }
        let web = try webPage(above: element, in: window, until: limit)
        guard try need(access.matches(web, .pageAddress, page), or: .context),
              try need(access.text(window, .role), or: .context) == kAXWindowRole,
              try need(access.text(window, .subrole), or: .context) == kAXStandardWindowSubrole,
              try need(access.flag(window, .main), or: .context),
              ImageGuideTextFacts.same(try need(access.frame(window), or: .context), bounds),
              try need(access.windowCount(app), or: .context) == 1 else { throw ImageGuideTypeRefusal.context }
        let evidence = try receipt(in: web, focused: element, until: limit)
        try unprotected(evidence)
        try unprotected(element)
        guard try need(access.selectedTextSettable(element), or: .role) else { throw ImageGuideTypeRefusal.role }
        let characters = try need(access.characters(element), or: .unverifiable)
        let selection = try need(access.selection(element), or: .unverifiable)
        guard characters >= 0, selection.length == 0, (0...characters).contains(selection.location) else {
            throw ImageGuideTypeRefusal.selection
        }
        guard try access.same(need(access.link(app, .focusedWindow), or: .context), window),
              try access.same(need(access.link(app, .focusedElement), or: .context), element),
              try need(access.flag(element, .focused), or: .context),
              try need(access.flag(app, .frontmost), or: .context) else { throw ImageGuideTypeRefusal.context }
        guard now() < limit else { throw ImageGuideTypeRefusal.failed }
        return Spot(window: window, web: web, element: element, evidence: evidence,
                    characters: characters, caret: selection.location)
    }

    /// The tree can veto an ambiguous focus, never supply a replacement.
    private func receipt(in web: AnyObject, focused: AnyObject, until limit: ContinuousClock.Instant) throws -> AnyObject {
        var queue = [web], index = 0, seenField = false
        var evidence: AnyObject?
        while index < queue.count {
            guard now() < limit else { throw ImageGuideTypeRefusal.failed }
            let node = queue[index]
            index += 1
            let role = try need(access.text(node, .role), or: .context)
            if role == "AXWebArea", index != 1 { throw ImageGuideTypeRefusal.context }
            if role == kAXTextAreaRole || role == kAXTextFieldRole {
                if try optional(access.matches(node, .fieldID, Fixture.fieldID)) == true {
                    guard !seenField, access.same(node, focused) else { throw ImageGuideTypeRefusal.context }
                    seenField = true
                }
                if try optional(access.matches(node, .fieldID, Fixture.evidenceID)) == true {
                    guard evidence == nil, role == kAXTextFieldRole else { throw ImageGuideTypeRefusal.context }
                    evidence = node
                }
                continue
            }
            if role == "AXComboBox" || role == kAXStaticTextRole { continue }
            let room = Self.maximumNodes - queue.count
            let children = try need(access.children(node, limit: room), or: .context)
            guard children.count <= room else { throw ImageGuideTypeRefusal.context }
            queue.append(contentsOf: children)
        }
        guard seenField, let evidence else { throw ImageGuideTypeRefusal.context }
        return evidence
    }

    /// The one web page between the field and its window. None means a browser
    /// control. Two mean a frame, whose outer page is unknown.
    private func webPage(above element: AnyObject, in window: AnyObject,
                         until limit: ContinuousClock.Instant) throws -> AnyObject {
        var node = element, page: AnyObject?
        for _ in 0..<Self.maximumClimb {
            guard now() < limit else { throw ImageGuideTypeRefusal.failed }
            let parent = try need(access.link(node, .parent), or: .context)
            if access.same(parent, window) {
                guard let page else { throw ImageGuideTypeRefusal.role }
                return page
            }
            if try need(access.text(parent, .role), or: .context) == "AXWebArea" {
                guard page == nil else { throw ImageGuideTypeRefusal.context }
                page = parent
            }
            node = parent
        }
        throw ImageGuideTypeRefusal.context
    }

    private func need<Value>(_ reply: ImageGuideChromeReply<Value>, or missing: ImageGuideTypeRefusal) throws -> Value {
        guard let value = try optional(reply) else { throw missing }
        return value
    }

    private func optional<Value>(_ reply: ImageGuideChromeReply<Value>) throws -> Value? {
        switch reply {
        case .value(let value): return value
        case .missing: return nil
        case .failed: throw ImageGuideTypeRefusal.failed
        }
    }
}
