import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CryptoKit
import Darwin
import Security

enum ImageGuideChromeIdentity {
    static let bundleIdentifier = "com.google.Chrome"
    /// Developer ID and Google's team. Not recorded by the proof, so the owner
    /// compares it with the installed copy first. A wrong value only refuses.
    static let signingRequirement = "anchor apple generic and identifier \"com.google.Chrome\""
        + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        + " and certificate leaf[subject.OU] = \"EQHXZ8M8AV\""
}

// MARK: - Read-only access checks

/// A point-in-time report. No target PID, window, session or delivery capability.
struct ImageGuideAccessDiagnostic: Equatable, Identifiable {
    enum Target {
        case chrome, textEdit

        var bundleIdentifier: String {
            switch self {
            case .chrome: return ImageGuideChromeIdentity.bundleIdentifier
            case .textEdit: return "com.apple.TextEdit"
            }
        }
    }

    enum Status: String {
        case granted = "Granted"
        case missing = "Not granted"
        case unknown = "Unknown"

        init(_ read: () throws -> Bool?) {
            guard let result = try? read() else { self = .unknown; return }
            self = result ? .granted : .missing
        }
    }

    let chromeAX: Status
    let postEvent: Status
    let textEditAX: Status
    let emitter: ImageGuideEmitter
    var id: pid_t { emitter.pid }

    var summary: String {
        switch (chromeAX, postEvent) {
        case (.granted, .granted): return "Chrome AX and Post Event granted."
        case (.missing, .missing): return "Chrome AX and Post Event not granted."
        case (.missing, .granted): return "Chrome AX not granted."
        case (.granted, .missing): return "Post Event not granted."
        case (.unknown, .unknown): return "Chrome AX and Post Event unknown."
        case (.unknown, .missing): return "Chrome AX unknown. Post Event not granted."
        case (.missing, .unknown): return "Chrome AX not granted. Post Event unknown."
        case (.unknown, .granted): return "Chrome AX unknown."
        case (.granted, .unknown): return "Post Event unknown."
        }
    }

    static func read(ax: (Target) throws -> Bool?, post: () throws -> Bool?,
                     emitter: () -> ImageGuideEmitter) -> Self {
        // Keep each failure local. The TextEdit control never gates either result.
        let chrome = Status { try ax(.chrome) }
        let posting = Status(post)
        let control = Status { try ax(.textEdit) }
        return Self(chromeAX: chrome, postEvent: posting, textEditAX: control, emitter: emitter())
    }

    static func current() -> Self {
        read(ax: { target in
            guard #available(macOS 27.3, *) else { return nil }
            return ImageGuidePreflight.trusted(target)
        }, post: { ImageGuidePreflight.mayPost() }, emitter: ImageGuideEmitter.current)
    }
}

private enum ImageGuidePreflight {
    static func mayPost() -> Bool { CGPreflightPostEventAccess() }

    @available(macOS 27.3, *)
    static func trusted(_ target: ImageGuideAccessDiagnostic.Target) -> Bool {
        let options = [key(kAXTrustedCheckOptionTargetBundleIdentifier): target.bundleIdentifier as CFString] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    private static func key(_ name: CFString) -> CFString { name }
    private static func key(_ name: Unmanaged<CFString>) -> CFString { name.takeUnretainedValue() }
}

/// Local evidence only. Signing details may come from disk. No signature
/// validation or inference about effective sandbox policy or persistent grants.
struct ImageGuideEmitter: Equatable {
    let bundleID: String?
    let pid: pid_t
    let path: String?
    let signingID: String?
    let teamID: String?
    let signer: String?
    let requirement: String?
    let sandboxEntitlement: String?

    static func current() -> Self {
        let pid = getpid()
        // proc_info.h defines the maximum as 4 * MAXPATHLEN (not imported by Swift).
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        var code: SecCode?
        var origin: SecStaticCode?
        if SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code {
            if SecCodeCopyStaticCode(code, SecCSFlags(), &origin) != errSecSuccess { origin = nil }
        }
        var info: CFDictionary?
        var requirement: SecRequirement?
        var description: CFString?
        if let origin {
            let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
            if SecCodeCopySigningInformation(origin, flags, &info) != errSecSuccess { info = nil }
            if SecCodeCopyDesignatedRequirement(origin, SecCSFlags(), &requirement) == errSecSuccess,
               let requirement {
                if SecRequirementCopyString(requirement, SecCSFlags(), &description) != errSecSuccess {
                    description = nil
                }
            }
        }
        return Self(bundleID: Bundle.main.bundleIdentifier, pid: pid,
                    path: length > 0 ? String(validatingUTF8: path) : nil,
                    info: info as? [String: Any], requirement: description as String?)
    }

    init(bundleID: String?, pid: pid_t, path: String?, info: [String: Any]?, requirement: String?) {
        self.bundleID = bundleID
        self.pid = pid
        self.path = path
        self.requirement = requirement
        signingID = info?[kSecCodeInfoIdentifier as String] as? String
        teamID = info?[kSecCodeInfoTeamIdentifier as String] as? String
        if let flags = info?[kSecCodeInfoFlags as String] as? NSNumber,
           SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc) {
            signer = "Ad hoc"
        } else if let id = info?[kSecCodeInfoSignerInfoSKID as String] as? Data, !id.isEmpty {
            signer = "Key ID " + id.map { String(format: "%02x", $0) }.joined()
        } else if let chain = info?[kSecCodeInfoCertificates as String] as? [SecCertificate],
                  let leaf = chain.first, let key = SecCertificateCopyKey(leaf),
                  let bytes = SecKeyCopyExternalRepresentation(key, nil) as Data? {
            // Identify the public key without displaying the certificate holder's name.
            signer = "Public key SHA-256 " + SHA256.hash(data: bytes)
                .map { String(format: "%02x", $0) }.joined()
        } else {
            signer = nil
        }
        if let entitlements = info?[kSecCodeInfoEntitlementsDict as String] as? [String: Any] {
            let key = "com.apple.security.app-sandbox"
            if let value = entitlements[key] as? Bool {
                sandboxEntitlement = value ? "True" : "False"
            } else {
                sandboxEntitlement = entitlements[key] == nil ? "Absent" : nil
            }
        } else {
            sandboxEntitlement = nil
        }
    }
}

// MARK: - Provider surface

enum ImageGuideChromeReply<Value> {
    case value(Value)
    /// Chrome answered that it has no such value.
    case missing
    /// No answer in time, an error, another type or another process.
    case failed
}

enum ImageGuideChromeLink { case focusedWindow, focusedElement, window, parent }
enum ImageGuideChromeText { case role, subrole }
enum ImageGuideChromeFlag { case focused, protected, main, frontmost }

/// All links must belong to the requested PID. No value, title or address
/// is needed to establish the identity of the focused control.
@MainActor protocol ImageGuideChromeReading: AnyObject {
    // Identity. None of these reaches Accessibility.
    func foreground(_ pid: pid_t) -> (bundleIdentifier: String, regular: Bool, instance: NSObject)?
    func copies() -> Int
    func signed(_ pid: pid_t) -> Bool
    func trusted() -> Bool

    func application(_ pid: pid_t) -> AnyObject?
    /// Reads the application's role. In the proof, Chrome named its focused field
    /// only after this read. It sets nothing.
    func wake(_ app: AnyObject)
    func same(_ a: AnyObject, _ b: AnyObject) -> Bool
    func link(_ source: AnyObject, _ link: ImageGuideChromeLink) -> ImageGuideChromeReply<AnyObject>
    func text(_ source: AnyObject, _ text: ImageGuideChromeText) -> ImageGuideChromeReply<String>
    func flag(_ source: AnyObject, _ flag: ImageGuideChromeFlag) -> ImageGuideChromeReply<Bool>
    func frame(_ window: AnyObject) -> ImageGuideChromeReply<CGRect>
    func characters(_ field: AnyObject) -> ImageGuideChromeReply<Int>
    func selection(_ field: AnyObject) -> ImageGuideChromeReply<NSRange>
    func selectedTextSettable(_ field: AnyObject) -> ImageGuideChromeReply<Bool>
    func windowCount(_ app: AnyObject) -> ImageGuideChromeReply<Int>
    func units(_ element: AnyObject) -> [UInt16]?
    func pause(_ seconds: TimeInterval)
}

@MainActor protocol ImageGuideChromeAccess: ImageGuideChromeReading {
    func enabled(_ field: AnyObject) -> ImageGuideChromeReply<Bool>
    func editable(_ field: AnyObject) -> ImageGuideChromeReply<Bool>
    func valueSettable(_ field: AnyObject) -> ImageGuideChromeReply<Bool>
    func selectionRanges(_ field: AnyObject) -> ImageGuideChromeReply<[NSRange]>
}

// MARK: - Native keyboard delivery

/// Creation can fail before dispatch. Once consumed the press cannot be posted
/// again. The system gives no acknowledgement of either event.
@MainActor final class ImageGuidePreparedPress {
    private var send: (() -> Void)?
    init(_ send: @escaping () -> Void) { self.send = send }

    func dispatchOnce() -> Bool {
        guard let send else { return false }
        self.send = nil
        send()
        return true
    }
}

@MainActor protocol ImageGuideKeyboardState {
    func mayPost() -> Bool
    func secureInput() -> Bool
    func plainLayout() -> Bool
    func modifiersDown() -> Bool
}

@MainActor protocol ImageGuideKeyboard: ImageGuideKeyboardState {
    func prepare(_ literal: ImageGuideChromeLiteral, for pid: pid_t) -> ImageGuidePreparedPress?
}

@MainActor private struct ImageGuideNativeKeyboard: ImageGuideKeyboard {
    func mayPost() -> Bool { ImageGuidePreflight.mayPost() }
    func secureInput() -> Bool { IsSecureEventInputEnabled() }

    func plainLayout() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let kind = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
        return CFEqual(Unmanaged<CFString>.fromOpaque(kind).takeUnretainedValue(), kTISTypeKeyboardLayout)
    }

    func modifiersDown() -> Bool {
        let keys: CGEventFlags = [.maskAlphaShift, .maskShift, .maskControl, .maskAlternate, .maskCommand,
                                  .maskSecondaryFn, .maskHelp, .maskNumericPad]
        return !CGEventSource.flagsState(.hidSystemState).isDisjoint(with: keys)
            || !CGEventSource.flagsState(.combinedSessionState).isDisjoint(with: keys)
    }

    func prepare(_ literal: ImageGuideChromeLiteral, for pid: pid_t) -> ImageGuidePreparedPress? {
        let units = literal.units
        guard pid > 1,
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return nil }
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            var count = 0
            var encoded = [UInt16](repeating: 0, count: units.count)
            event.keyboardGetUnicodeString(maxStringLength: encoded.count, actualStringLength: &count, unicodeString: &encoded)
            guard count == units.count, encoded == units else { return nil }
        }
        return ImageGuidePreparedPress {
            down.postToPid(pid)
            up.postToPid(pid)
        }
    }
}

// MARK: - Spoken webpage typing

/// An admission limit, not a guarantee of native delivery. The complete
/// literal must round-trip in both events and match the field and caret.
struct ImageGuideChromeLiteral {
    static let maximumUnits = 512
    let units: [UInt16]

    static func hasVerb(_ transcript: String) -> Bool {
        let start = transcript.unicodeScalars.prefix(5)
        guard start.prefix(4).allSatisfy({ $0.isASCII }),
              String(start.prefix(4)).lowercased() == "type" else { return false }
        return start.count == 4 || start.last?.properties.isWhitespace == true
    }

    init?(_ transcript: String) {
        guard Self.hasVerb(transcript), transcript.utf8.dropFirst(4).first == 0x20 else { return nil }
        // Count only the payload. One extra unit detects overflow without
        // copying an unbounded transcript or accepting a truncated prefix.
        let units = Array(transcript.utf16.dropFirst(5).prefix(Self.maximumUnits + 1))
        guard (1...Self.maximumUnits).contains(units.count) else { return nil }
        let payload = transcript.unicodeScalars.dropFirst(5)
        guard payload.contains(where: { !$0.properties.isWhitespace && $0.properties.generalCategory != .format }),
              payload.allSatisfy({ scalar in
                  !CharacterSet.newlines.contains(scalar) && scalar.properties.generalCategory != .control
                      && !(0xF700...0xF8FF).contains(scalar.value)
                      && !scalar.properties.isBidiControl
              }) else { return nil }
        self.units = units
    }
}

@MainActor protocol ImageGuideChromeTarget: AnyObject {
    var matchedApp: String? { get }
    func bind(owner: pid_t, window: CGRect) -> ImageGuideTypeBinding
    func insert(_ token: ImageGuideTypeToken, literal: ImageGuideChromeLiteral?, valid: () -> Bool) -> ImageGuideTypeOutcome
    func release()
}

@MainActor final class ImageGuideChromeTyping: ImageGuideChromeTarget {
    private typealias Refusal = ImageGuideTypeRefusal
    private struct Target {
        let pid: pid_t
        let process: NSObject
        let bounds: CGRect
        let window: AnyObject
        let web: AnyObject
        let element: AnyObject
        let role: String
    }

    private struct State: Equatable {
        let units: [UInt16]
        let range: NSRange

        var digest: SHA256.Digest {
            var hash = SHA256()
            units.withUnsafeBytes { hash.update(bufferPointer: $0) }
            return hash.finalize()
        }

        // AX offsets count UTF-16 units. Validate both endpoints, including
        // collapsed ranges inside surrogate pairs or extended graphemes.
        init(_ units: [UInt16], _ range: NSRange) throws {
            guard units.count <= ImageGuideChromeTyping.maximumUnits,
                  range.location >= 0, range.location <= units.count,
                  range.length >= 0, range.length <= units.count - range.location else { throw Refusal.selection }
            let text = String(decoding: units, as: UTF16.self)
            guard text.utf16.elementsEqual(units) else { throw Refusal.unverifiable }
            let end = range.location + range.length
            var offset = 0, foundStart = range.location == 0
            for character in text {
                if offset >= end { break }
                offset += character.utf16.count
                if offset == range.location { foundStart = true }
            }
            guard foundStart, offset == end else { throw Refusal.selection }
            self.units = units
            self.range = range
        }

        func replacing(with literal: ImageGuideChromeLiteral) throws -> State {
            let end = range.location + range.length
            var result = units
            result.replaceSubrange(range.location..<end, with: literal.units)
            return try State(result, NSRange(location: range.location + literal.units.count, length: 0))
        }
    }

    /// Never keep the field text across speech. The digest detects edits
    /// that leave both the UTF-16 length and selection unchanged.
    private struct Bound {
        let token: ImageGuideTypeToken
        let target: Target
        let digest: SHA256.Digest
        let range: NSRange
        let expires: ContinuousClock.Instant
    }

    nonisolated static let maximumUnits = 65_536
    static let wakeWaits: [TimeInterval] = [0.1, 0.25, 0.4]
    static let settleWaits: [TimeInterval] = [0.05, 0.1, 0.2, 0.4]
    static let stabilityWait: TimeInterval = 0.3

    private let access: any ImageGuideChromeAccess
    private let keyboard: any ImageGuideKeyboard
    private let now: () -> ContinuousClock.Instant
    private var bound: Bound?
    private(set) var matchedApp: String?

    init(access: any ImageGuideChromeAccess, keyboard: any ImageGuideKeyboard,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.access = access
        self.keyboard = keyboard
        self.now = now
    }

    func release() {
        bound = nil
        matchedApp = nil
    }

    private func process(_ pid: pid_t) -> NSObject? {
        guard pid > 1, pid != getpid(), let app = access.foreground(pid), app.regular,
              app.bundleIdentifier == ImageGuideChromeIdentity.bundleIdentifier,
              access.copies() == 1, access.signed(pid) else { return nil }
        return app.instance
    }

    func bind(owner: pid_t, window bounds: CGRect) -> ImageGuideTypeBinding {
        release()
        let limit = now() + .seconds(1)
        guard let instance = process(owner) else { return .unsupported }
        matchedApp = "Chrome"
        do {
            let (target, initial) = try observe(owner, instance, bounds, until: limit)
            let stable = try recheck(target, until: limit)
            guard stable == initial else { throw Refusal.changed }
            let digest = initial.digest
            guard now() < limit else { throw Refusal.failed }
            let token = ImageGuideTypeToken()
            bound = Bound(token: token, target: target, digest: digest, range: initial.range, expires: now() + .seconds(25))
            return .bound(token)
        } catch { return .refused(error as? Refusal ?? .failed) }
    }

    private func permissions() throws {
        guard access.trusted() else { throw Refusal.chromeAX }
        guard keyboard.mayPost() else { throw Refusal.postEvent }
    }

    private func keyboardReady(allowHeldFn: Bool = false) throws {
        guard !keyboard.secureInput() else { throw Refusal.secure }
        guard keyboard.plainLayout(), allowHeldFn || !keyboard.modifiersDown() else { throw Refusal.stopped }
    }

    func insert(_ token: ImageGuideTypeToken, literal: ImageGuideChromeLiteral?,
                valid: () -> Bool) -> ImageGuideTypeOutcome {
        guard let bound, bound.token == token else { return .refused(.stopped) }
        self.bound = nil
        let limit = min(bound.expires, now() + .seconds(1))
        let press: ImageGuidePreparedPress, before: State, expected: State
        do {
            guard let literal, valid(), now() < limit else { throw Refusal.stopped }
            try keyboardReady()
            before = try recheck(bound.target, until: limit, command: true)
            guard before.range == bound.range, before.digest == bound.digest else { throw Refusal.changed }
            expected = try before.replacing(with: literal)
            guard valid(), now() < limit, let prepared = keyboard.prepare(literal, for: bound.target.pid)
            else { throw Refusal.stopped }
            press = prepared
            // Event preparation grants no authority. Resolve focus from the PID
            // again and compare the complete preimage and exact selected range.
            guard valid() else { throw Refusal.stopped }
            guard try recheck(bound.target, until: limit, command: true) == before else { throw Refusal.changed }
            try permissions()
            try keyboardReady()
            guard valid(), now() < limit else { throw Refusal.stopped }
        } catch { return .refused(error as? Refusal ?? .failed) }

        // The event targets the PID. Chrome can still move focus after our last read.
        let deadline = min(bound.expires, now() + .seconds(2))
        guard press.dispatchOnce() else { return .refused(.stopped) }
        return confirms(bound.target, before: before, expected: expected, until: deadline, valid: valid)
            ? .typed : .unconfirmed
    }

    private func confirms(_ target: Target, before: State, expected: State,
                          until limit: ContinuousClock.Instant, valid: () -> Bool) -> Bool {
        func sample() throws -> Bool {
            guard valid(), now() < limit else { throw Refusal.stopped }
            let observed = try recheck(target, until: limit, command: true)
            guard valid(), now() < limit, observed == before || observed == expected else { throw Refusal.changed }
            return observed == expected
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

    private func recheck(_ target: Target, until limit: ContinuousClock.Instant, command: Bool = false) throws -> State {
        try observe(target.pid, target.process, target.bounds, matching: target, until: limit, command: command).1
    }

    private func observe(_ pid: pid_t, _ instance: NSObject, _ bounds: CGRect, matching prior: Target? = nil,
                         until limit: ContinuousClock.Instant, command: Bool = false) throws -> (Target, State) {
        guard now() < limit, process(pid)?.isEqual(instance) == true else { throw Refusal.target }
        try permissions()
        try keyboardReady(allowHeldFn: !command)
        guard now() < limit, let app = access.application(pid) else { throw Refusal.failed }
        let window = try need(access.link(app, .focusedWindow))
        var focus = access.link(app, .focusedElement)
        // Only an absent initial focus can warm up. Never wait out a mismatch.
        if prior == nil, case .missing = focus {
            access.wake(app)
            for wait in Self.wakeWaits {
                guard now() + .seconds(wait) < limit else { throw Refusal.failed }
                access.pause(wait)
                guard try need(access.flag(app, .frontmost)) else { throw Refusal.context }
                focus = access.link(app, .focusedElement)
                if case .missing = focus { continue }
                break
            }
        }
        let element = try need(focus)
        if let prior {
            guard access.same(window, prior.window), access.same(element, prior.element) else { throw Refusal.changed }
        }
        guard !access.same(element, window) else { throw Refusal.role }
        try unprotectedField(element)
        let role = try need(access.text(element, .role))
        guard role == kAXTextFieldRole || role == kAXTextAreaRole else { throw Refusal.role }
        let web = try webPage(above: element, in: window, until: limit)
        if let prior {
            guard access.same(web, prior.web), role == prior.role else { throw Refusal.changed }
        }
        let target = Target(pid: pid, process: instance, bounds: bounds, window: window,
                            web: web, element: element, role: role)
        try checkWindow(app, target)
        try checkFocus(app, target)
        try unprotectedField(element)
        let range = try selection(element)
        let count = try need(access.characters(element))
        guard (0...Self.maximumUnits).contains(count) else { throw Refusal.unverifiable }
        guard range.location >= 0, range.location <= count,
              range.length >= 0, range.length <= count - range.location else { throw Refusal.selection }
        try checkFocus(app, target)
        try permissions()
        try keyboardReady(allowHeldFn: !command)
        try editableField(element)
        guard now() < limit, let units = access.units(element), units.count == count else { throw Refusal.unverifiable }
        let state = try State(units, range)
        // Bracket each value read with ownership, eligibility and focus checks.
        guard now() < limit, process(pid)?.isEqual(instance) == true else { throw Refusal.target }
        try checkWindow(app, target)
        guard try access.same(webPage(above: element, in: window, until: limit), web),
              try need(access.text(element, .role)) == role else { throw Refusal.changed }
        try editableField(element)
        guard try need(access.characters(element)) == count, try selection(element) == range else { throw Refusal.changed }
        try checkFocus(app, target)
        if command {
            // A same-length change during the AX walk is invisible to count
            // and range. Finish with a fresh value on this exact focus.
            try permissions()
            try keyboardReady()
            try editableField(element)
            guard now() < limit, access.units(element) == units else { throw Refusal.changed }
            // The final value read can itself span a process, window or
            // page change, even if the same field still reports focus.
            guard process(pid)?.isEqual(instance) == true,
                  try need(access.text(element, .role)) == role else { throw Refusal.changed }
            try checkWindow(app, target)
            guard try access.same(webPage(above: element, in: window, until: limit), web)
            else { throw Refusal.changed }
            try editableField(element)
            guard try selection(element) == range else { throw Refusal.changed }
            try checkFocus(app, target)
            try permissions()
        }
        try keyboardReady(allowHeldFn: !command)
        guard now() < limit else { throw Refusal.failed }
        return (target, state)
    }

    private func checkWindow(_ app: AnyObject, _ target: Target) throws {
        let window = target.window
        guard try need(access.text(window, .role)) == kAXWindowRole,
              try need(access.text(window, .subrole)) == kAXStandardWindowSubrole,
              try need(access.flag(window, .main)), try need(access.windowCount(app)) == 1,
              ImageGuideTextFacts.same(try need(access.frame(window)), target.bounds),
              try access.same(need(access.link(target.element, .window)), window) else { throw Refusal.context }
        for node in [window, target.web] {
            if try optional(access.flag(node, .protected)) == true { throw Refusal.secure }
        }
    }

    private func checkFocus(_ app: AnyObject, _ target: Target) throws {
        guard try need(access.flag(app, .frontmost)),
              try access.same(need(access.link(app, .focusedWindow)), target.window),
              try access.same(need(access.link(app, .focusedElement)), target.element),
              try need(access.flag(target.element, .focused)) else { throw Refusal.context }
    }

    private func unprotectedField(_ element: AnyObject) throws {
        if let subrole = try optional(access.text(element, .subrole)) {
            throw subrole == kAXSecureTextFieldSubrole ? Refusal.secure : Refusal.role
        }
        guard try need(access.flag(element, .protected)) == false else { throw Refusal.secure }
    }

    private func editableField(_ element: AnyObject) throws {
        // AXIsEditable is optional. A negative answer vetoes both positive
        // settable checks. Failure to read any of these attributes refuses.
        guard try need(access.enabled(element)), try optional(access.editable(element)) != false,
              try need(access.selectedTextSettable(element)), try need(access.valueSettable(element))
        else { throw Refusal.role }
        try unprotectedField(element)
    }

    private func selection(_ element: AnyObject) throws -> NSRange {
        let range = try need(access.selection(element))
        // The plural AX attribute is optional for single-selection controls.
        if let ranges = try optional(access.selectionRanges(element)), ranges != [range] { throw Refusal.selection }
        return range
    }

    /// Never search for a replacement. The sole focused element must reach
    /// its actual window through exactly one web area, without nested editors.
    private func webPage(above element: AnyObject, in window: AnyObject,
                         until limit: ContinuousClock.Instant) throws -> AnyObject {
        var node = element, page: AnyObject?
        for _ in 0..<40 {
            guard now() < limit else { throw Refusal.failed }
            let parent = try need(access.link(node, .parent))
            if access.same(parent, window) {
                guard let page else { throw Refusal.role }
                return page
            }
            switch try need(access.text(parent, .role)) {
            case "AXWebArea":
                guard page == nil else { throw Refusal.context }
                page = parent
            case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXWindowRole: throw Refusal.context
            default: break
            }
            node = parent
        }
        throw Refusal.context
    }

    private func need<Value>(_ reply: ImageGuideChromeReply<Value>) throws -> Value {
        guard let value = try optional(reply) else { throw Refusal.context }
        return value
    }

    private func optional<Value>(_ reply: ImageGuideChromeReply<Value>) throws -> Value? {
        switch reply {
        case .value(let value): return value
        case .missing: return nil
        case .failed: throw Refusal.failed
        }
    }
}

// MARK: - Choice of rules

/// TextEdit's rules decide first and are unchanged. Chrome's are asked only if no
/// TextEdit rule applies, and never for the test arm, which promises TextEdit.
@MainActor final class ImageGuideTypingTargets {
    private let textEdit: ImageGuideSemanticTyping
    private let chrome: any ImageGuideChromeTarget
    private enum Route { case textEdit, chrome }
    private var selected: (token: ImageGuideTypeToken, route: Route)?

    init(textEdit: ImageGuideSemanticTyping, chrome: any ImageGuideChromeTarget) {
        self.textEdit = textEdit
        self.chrome = chrome
    }

    var matchedApp: String? { textEdit.matchedApp ?? chrome.matchedApp }
    var chromeMatched: Bool { chrome.matchedApp != nil }

    func bind(owner: pid_t, window: CGRect, scope: ImageGuideTypeScope) -> ImageGuideTypeBinding {
        selected = nil
        chrome.release()
        let binding = textEdit.bind(owner: owner, window: window, scope: scope)
        if case .bound(let token) = binding { selected = (token, .textEdit) }
        guard binding == .unsupported, scope == .caret else { return binding }
        let page = chrome.bind(owner: owner, window: window)
        if case .bound(let token) = page { selected = (token, .chrome) }
        return page
    }

    func insert(_ token: ImageGuideTypeToken, literal: ImageGuideChromeLiteral? = nil,
                valid: () -> Bool) -> ImageGuideTypeOutcome {
        guard let selected, selected.token == token else { return .refused(.stopped) }
        self.selected = nil
        switch selected.route {
        case .textEdit:
            guard literal == nil else { return .refused(.stopped) }
            return textEdit.insert(token, valid: valid)
        case .chrome: return chrome.insert(token, literal: literal, valid: valid)
        }
    }

    func release() {
        selected = nil
        textEdit.release()
        chrome.release()
    }
}

// MARK: - Native provider

extension ImageGuideChromeTyping {
    convenience init() { self.init(access: ImageGuideChromeLive(), keyboard: ImageGuideNativeKeyboard()) }
}

/// Only the production resolver can attach to native access.
@MainActor private final class ImageGuideChromeLive: ImageGuideChromeAccess {
    /// Limits each single message, including each tree read.
    private static let timeout: Float = 0.25

    func foreground(_ pid: pid_t) -> (bundleIdentifier: String, regular: Bool, instance: NSObject)? {
        guard getuid() != 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let bundle = app.bundleIdentifier else { return nil }
        return (bundle, app.activationPolicy == .regular, app)
    }

    func copies() -> Int {
        NSRunningApplication.runningApplications(withBundleIdentifier: ImageGuideChromeIdentity.bundleIdentifier).count
    }

    func signed(_ pid: pid_t) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(ImageGuideChromeIdentity.signingRequirement as CFString,
                                             SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
    }

    /// Target-specific, read-only preflight. Never prompts.
    func trusted() -> Bool {
        guard #available(macOS 27.3, *) else { return false }
        return ImageGuidePreflight.trusted(.chrome)
    }

    func application(_ pid: pid_t) -> AnyObject? {
        let app = AXUIElementCreateApplication(pid)
        var owner: pid_t = 0
        guard AXUIElementGetPid(app, &owner) == .success, owner == pid else { return nil }
        return AXUIElementSetMessagingTimeout(app, Self.timeout) == .success ? app : nil
    }

    func wake(_ app: AnyObject) { _ = text(app, .role) }

    func same(_ a: AnyObject, _ b: AnyObject) -> Bool { CFEqual(a, b) }

    func link(_ source: AnyObject, _ link: ImageGuideChromeLink) -> ImageGuideChromeReply<AnyObject> {
        let name: String
        switch link {
        case .focusedWindow: name = kAXFocusedWindowAttribute
        case .focusedElement: name = kAXFocusedUIElementAttribute
        case .window: name = kAXWindowAttribute
        case .parent: name = kAXParentAttribute
        }
        return Self.copy(source, name) { Self.owned($0, by: source) }
    }

    func text(_ source: AnyObject, _ text: ImageGuideChromeText) -> ImageGuideChromeReply<String> {
        Self.copy(source, text == .role ? kAXRoleAttribute : kAXSubroleAttribute) { $0 as? String }
    }

    func flag(_ source: AnyObject, _ flag: ImageGuideChromeFlag) -> ImageGuideChromeReply<Bool> {
        let name: String
        switch flag {
        case .focused: name = kAXFocusedAttribute
        case .protected: name = NSAccessibility.Attribute.containsProtectedContent.rawValue
        case .main: name = kAXMainAttribute
        case .frontmost: name = kAXFrontmostAttribute
        }
        return Self.copy(source, name, Self.boolean)
    }

    func frame(_ window: AnyObject) -> ImageGuideChromeReply<CGRect> {
        let origin = Self.copy(window, kAXPositionAttribute) { Self.unbox($0, .cgPoint, CGPoint.zero) }
        let size = Self.copy(window, kAXSizeAttribute) { Self.unbox($0, .cgSize, CGSize.zero) }
        guard case .value(let corner) = origin, case .value(let extent) = size else { return .failed }
        return .value(CGRect(origin: corner, size: extent))
    }

    func characters(_ field: AnyObject) -> ImageGuideChromeReply<Int> {
        Self.copy(field, kAXNumberOfCharactersAttribute) { $0 as? Int }
    }

    func selection(_ field: AnyObject) -> ImageGuideChromeReply<NSRange> {
        Self.copy(field, kAXSelectedTextRangeAttribute) { value in
            Self.unbox(value, .cfRange, CFRange(location: -1, length: -1)).map {
                NSRange(location: $0.location, length: $0.length)
            }
        }
    }

    func selectionRanges(_ field: AnyObject) -> ImageGuideChromeReply<[NSRange]> {
        Self.copy(field, kAXSelectedTextRangesAttribute) { value in
            guard let values = value as? [AnyObject], values.count == 1,
                  let only = Self.unbox(values[0], .cfRange, CFRange(location: -1, length: -1)) else { return nil }
            return [NSRange(location: only.location, length: only.length)]
        }
    }

    func enabled(_ field: AnyObject) -> ImageGuideChromeReply<Bool> {
        Self.copy(field, kAXEnabledAttribute, Self.boolean)
    }

    func editable(_ field: AnyObject) -> ImageGuideChromeReply<Bool> {
        Self.copy(field, kAXIsEditableAttribute, Self.boolean)
    }

    private static func boolean(_ value: AnyObject) -> Bool? {
        guard CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value as? Bool
    }

    func selectedTextSettable(_ field: AnyObject) -> ImageGuideChromeReply<Bool> {
        settable(field, kAXSelectedTextAttribute)
    }

    func valueSettable(_ field: AnyObject) -> ImageGuideChromeReply<Bool> {
        settable(field, kAXValueAttribute)
    }

    private func settable(_ field: AnyObject, _ attribute: String) -> ImageGuideChromeReply<Bool> {
        guard let element = Self.element(field) else { return .failed }
        var answer = DarwinBoolean(false)
        switch AXUIElementIsAttributeSettable(element, attribute as CFString, &answer) {
        case .success: return .value(answer.boolValue)
        case .noValue, .attributeUnsupported: return .missing
        default: return .failed
        }
    }

    func windowCount(_ app: AnyObject) -> ImageGuideChromeReply<Int> {
        guard let app = Self.element(app) else { return .failed }
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(app, kAXWindowsAttribute as CFString, &count) == .success
        else { return .failed }
        return .value(count)
    }

    /// Copy the entire bounded UTF-16 value without lossy bridging.
    func units(_ element: AnyObject) -> [UInt16]? {
        let reply = Self.copy(element, kAXValueAttribute) { value -> [UInt16]? in
            guard let string = value as? NSString, (0...ImageGuideChromeTyping.maximumUnits).contains(string.length)
            else { return nil }
            if string.length == 0 { return [] }
            var units = [UInt16](repeating: 0, count: string.length)
            string.getCharacters(&units, range: NSRange(location: 0, length: units.count))
            return units
        }
        guard case .value(let units) = reply else { return nil }
        return units
    }

    /// Blocks without running the run loop, so no other IRIS event can interleave.
    func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    // MARK: Shared reads

    private static func copy<T>(_ source: AnyObject, _ name: String,
                                _ decode: (AnyObject) -> T?) -> ImageGuideChromeReply<T> {
        guard let element = Self.element(source) else { return .failed }
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success:
            guard let value else { return .missing }
            guard let decoded = decode(value) else { return .failed }
            return .value(decoded)
        case .noValue, .attributeUnsupported: return .missing
        default: return .failed
        }
    }

    private static func element(_ source: AnyObject) -> AXUIElement? {
        guard CFGetTypeID(source) == AXUIElementGetTypeID() else { return nil }
        return (source as! AXUIElement)
    }

    /// An element of the same process as its source, with the same time limit.
    private static func owned(_ value: AnyObject, by source: AnyObject) -> AnyObject? {
        guard let found = element(value), let origin = element(source) else { return nil }
        var owner: pid_t = 0, expected: pid_t = 0
        guard AXUIElementGetPid(origin, &expected) == .success, AXUIElementGetPid(found, &owner) == .success,
              expected > 0, owner == expected,
              AXUIElementSetMessagingTimeout(found, timeout) == .success else { return nil }
        return found
    }

    private static func unbox<T>(_ value: AnyObject, _ kind: AXValueType, _ empty: T) -> T? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let boxed = value as! AXValue
        var result = empty
        guard AXValueGetType(boxed) == kind, withUnsafeMutableBytes(of: &result, { bytes in
            guard let address = bytes.baseAddress else { return false }
            return AXValueGetValue(boxed, kind, address)
        }) else { return nil }
        return result
    }
}
