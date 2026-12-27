import AppKit
import ApplicationServices
import CryptoKit
import Security

// MARK: - Fixed action and target policy

/// The one spoken command IRIS acts on. Only the final transcript is compared,
/// after folding case, punctuation and repeated spaces, and nothing else. The
/// inserted text is always this fixed literal, never words from speech, the
/// screen or the model.
enum ImageGuideTypeCommand: String {
    case greeting = "Hello from IRIS"
    private static let spoken = ["type", "hello", "from", "iris"]

    static func matches(_ heard: String) -> Bool {
        guard !heard.isEmpty, heard.utf8.count <= 64 else { return false }
        var folded = String.UnicodeScalarView()
        for scalar in heard.unicodeScalars where !CharacterSet.punctuationCharacters.contains(scalar) {
            folded.append(scalar == " " || scalar == "\t" ? " " : scalar)
        }
        return String(folded).lowercased().split(separator: " ").map(String.init) == spoken
    }
}

/// Why nothing was typed. Fixed categories only. Never content, a title or an error text.
enum ImageGuideTypeRefusal: Error, Equatable, CaseIterable {
    /// No signed foreground profile matches this target.
    case target
    /// macOS does not allow IRIS to use Accessibility for this target.
    case consent
    /// First failed Chrome preflight. No conclusion about a later check.
    case chromeAX, postEvent
    /// The focused window is not the one this session captured, or focus is unclear.
    case context
    /// The focused element is not an editable document text area.
    case role
    case secure
    /// Only the speech-free test arm requires an empty, unsaved document.
    case notBlank
    case selection
    /// Cannot establish an exact preimage or a safe character boundary.
    case unverifiable
    /// The document, length, focus or insertion point changed during the session.
    case changed
    /// The session ended, expired or was dismissed.
    case stopped
    /// The provider did not answer in time, or an Accessibility call failed.
    case failed
}

enum ImageGuideTypeOutcome: Equatable {
    /// Same target, exact UTF-16 result and advanced insertion point.
    case typed
    /// The one insertion was attempted and its result is uncertain. Never retried.
    case unconfirmed
    case refused(ImageGuideTypeRefusal)
}

/// Names one bound target held by the adapter. Carries no element or content.
struct ImageGuideTypeToken: Equatable {
    private let id = UUID()
}

enum ImageGuideTypeBinding: Equatable {
    /// No matching profile. The session stays read-only, exactly as before.
    case unsupported
    case bound(ImageGuideTypeToken)
    case refused(ImageGuideTypeRefusal)
}

enum ImageGuideTypeScope { case caret, blankTest }

/// Compare saved document identities even when a window and editor are reused.
/// Never retain the location itself or open the file.
struct ImageGuideDocumentID: Equatable {
    private let digest: SHA256.Digest
    init(_ location: String) { digest = SHA256.hash(data: Data(location.utf8)) }
}

/// The reviewed editor shapes. `ImageGuideTextFacts.refusal` is the shared rule
/// for all of them, and a shape can only narrow it. No shape admits another
/// role, a subrole, a protected field or a selection.
enum ImageGuideFieldShape {
    /// A saved document, or a window that reports having none. Proven on TextEdit in M10.
    case documentTextArea
    /// The window must name a saved document. For an app where no document
    /// identity is not known to mean an unsaved document.
    case savedDocumentTextArea
}

/// Only metadata survives during speech.
struct ImageGuideTextFacts {
    var windowRole: String?
    var windowSubrole: String?
    var windowMain: Bool?
    var windowFrame: CGRect?
    /// Nil for an unsaved document. An unreadable identity fails the provider read.
    var document: ImageGuideDocumentID?
    /// The focused element reports the focused window as its own.
    var elementInWindow: Bool
    var elementFocused: Bool
    var elementRole: String?
    var elementSubrole: String?
    /// The provider flagged the window or field as protected.
    var protectedContent: Bool
    /// The selected text can be replaced.
    var insertable: Bool
    var characters: Int?
    var selection: NSRange?

    /// The singular range must agree with a single selection from the provider.
    var singleSelection: Bool

    func refusal(window bounds: CGRect, scope: ImageGuideTypeScope = .caret,
                 field: ImageGuideFieldShape = .documentTextArea) -> ImageGuideTypeRefusal? {
        guard windowRole == kAXWindowRole, windowSubrole == kAXStandardWindowSubrole, windowMain == true,
              let frame = windowFrame, Self.same(frame, bounds), elementInWindow, elementFocused else { return .context }
        if protectedContent || elementSubrole == kAXSecureTextFieldSubrole { return .secure }
        guard elementRole == kAXTextAreaRole, elementSubrole == nil, insertable else { return .role }
        guard let characters, characters >= 0, let selection else { return .context }
        if scope == .blankTest && (document != nil || characters != 0) { return .notBlank }
        switch field {
        case .documentTextArea: break
        case .savedDocumentTextArea: if document == nil { return .unverifiable }
        }
        guard singleSelection, selection.length == 0, selection.location != NSNotFound,
              (0...characters).contains(selection.location) else { return .selection }
        return nil
    }

    /// Both rectangles use global top-left coordinates. One point of rounding is allowed.
    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        let values = [a.origin.x, a.origin.y, a.size.width, a.size.height,
                      b.origin.x, b.origin.y, b.size.width, b.size.height]
        guard values.allSatisfy(\.isFinite), a.size.width > 0, a.size.height > 0,
              b.size.width > 0, b.size.height > 0 else { return false }
        return abs(a.origin.x - b.origin.x) <= 1 && abs(a.origin.y - b.origin.y) <= 1
            && abs(a.size.width - b.size.width) <= 1 && abs(a.size.height - b.size.height) <= 1
    }
}

/// One read of the target. The two handles stay inside the adapter.
struct ImageGuideTextRead {
    let facts: ImageGuideTextFacts
    let window: AnyObject
    let element: AnyObject
}

/// One supported app: who it is and which reviewed editor shape it has. Static
/// policy only. Neither a transcript nor a window supplies a profile. Time
/// limits, size limit, action and confirmation are shared and not configurable.
struct ImageGuideTargetProfile: Equatable {
    let bundleIdentifier: String
    let signingRequirement: String
    /// Fixed name for pill messages. Never read from the app.
    let name: String
    let field: ImageGuideFieldShape
}

/// Synchronous provider for one foreground process. A read must check ownership
/// of both focus handles and their containing window. No arbitrary text setter.
@MainActor protocol ImageGuideSemanticAccess: AnyObject {
    func foreground(_ pid: pid_t) -> (bundleIdentifier: String, regular: Bool)?
    func signed(_ pid: pid_t, as profile: ImageGuideTargetProfile) -> Bool
    func trusted(for profile: ImageGuideTargetProfile) -> Bool
    func read(_ pid: pid_t, until deadline: ContinuousClock.Instant) -> ImageGuideTextRead?
    func same(_ a: AnyObject, _ b: AnyObject) -> Bool
    func insert(_ command: ImageGuideTypeCommand, into element: AnyObject) -> Bool
    func units(in element: AnyObject, count: Int) -> [UInt16]?
}

/// Shared by every configured profile. A new capture supersedes any prior
/// capability. Only a fresh observation of the same target may spend it.
@MainActor final class ImageGuideSemanticTyping {
    private struct Focus {
        let profile: ImageGuideTargetProfile
        let pid: pid_t
        let bounds: CGRect
        let window: AnyObject
        let element: AnyObject
        let document: ImageGuideDocumentID?
        var count: Int
        var caret: Int
    }

    // Bound synchronous AX transfers and leave room for the literal on readback.
    static let maximumUnits = 1_048_576

    private let profiles: [ImageGuideTargetProfile]
    private let access: any ImageGuideSemanticAccess
    private let now: () -> ContinuousClock.Instant
    private var binding: (token: ImageGuideTypeToken, focus: Focus)?
    /// Name of the genuine supported app seen by the last bind, for messages only.
    /// Also set when that bind then refused. It authorizes nothing.
    private(set) var matchedApp: String?

    init(profiles: [ImageGuideTargetProfile], access: any ImageGuideSemanticAccess,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.profiles = profiles
        self.access = access
        self.now = now
    }

    /// Two profiles for one app would make its policy ambiguous, so neither applies.
    private func onlyProfile(for bundle: String) -> ImageGuideTargetProfile? {
        let matches = profiles.filter { $0.bundleIdentifier == bundle }
        return matches.count == 1 ? matches[0] : nil
    }

    private func inspect(_ pid: pid_t, window bounds: CGRect, matching prior: Focus? = nil,
                         scope: ImageGuideTypeScope = .caret,
                         until deadline: ContinuousClock.Instant) -> Result<Focus, ImageGuideTypeRefusal> {
        guard pid > 0, pid != getpid(), let app = access.foreground(pid), app.regular,
              let profile = onlyProfile(for: app.bundleIdentifier),
              prior == nil || prior?.profile == profile,
              // The speech-free test arm promises TextEdit only, whatever else is supported.
              scope == .caret || profile == .textEdit,
              now() < deadline, access.signed(pid, as: profile) else { return .failure(.target) }
        if prior == nil { matchedApp = profile.name }
        guard now() < deadline else { return .failure(.failed) }
        guard access.trusted(for: profile) else { return .failure(.consent) }
        guard now() < deadline, let read = access.read(pid, until: deadline), now() < deadline else {
            return .failure(.failed)
        }
        if let prior {
            guard access.same(read.window, prior.window), access.same(read.element, prior.element) else {
                return .failure(.changed)
            }
        }
        let facts = read.facts
        if let refusal = facts.refusal(window: bounds, scope: scope, field: profile.field) { return .failure(refusal) }
        guard let count = facts.characters, let caret = facts.selection?.location else { return .failure(.context) }
        if let prior, prior.document != facts.document || prior.count != count || prior.caret != caret {
            return .failure(.changed)
        }
        return .success(Focus(profile: profile, pid: pid, bounds: bounds, window: read.window,
                              element: read.element, document: facts.document, count: count, caret: caret))
    }

    func bind(owner: pid_t, window bounds: CGRect, scope: ImageGuideTypeScope = .caret) -> ImageGuideTypeBinding {
        release()
        switch inspect(owner, window: bounds, scope: scope, until: now() + .seconds(1)) {
        case .failure(.target): return .unsupported
        case .failure(let reason): return .refused(reason)
        case .success(let focus):
            let token = ImageGuideTypeToken()
            binding = (token, focus)
            return .bound(token)
        }
    }

    /// A zero-length NSRange can bridge successfully inside a grapheme.
    /// Count whole Swift Characters in the same UTF-16 coordinates used by AX.
    private static func isBoundary(_ caret: Int, in units: [UInt16]) -> Bool {
        let text = String(decoding: units, as: UTF16.self)
        guard text.utf16.elementsEqual(units) else { return false }
        if caret == units.count { return true }
        var offset = 0
        for character in text {
            if offset >= caret { return offset == caret }
            offset += character.utf16.count
        }
        return false
    }

    func insert(_ token: ImageGuideTypeToken, valid: () -> Bool) -> ImageGuideTypeOutcome {
        guard let binding, binding.token == token else { return .refused(.stopped) }
        self.binding = nil
        guard valid() else { return .refused(.stopped) }
        let prior = binding.focus
        let deadline = now() + .seconds(1)
        func recheck(_ expected: Focus) -> Result<Focus, ImageGuideTypeRefusal> {
            inspect(expected.pid, window: expected.bounds, matching: expected, until: deadline)
        }

        let command = ImageGuideTypeCommand.greeting
        let literal = command.rawValue.utf16
        guard prior.count <= Self.maximumUnits - literal.count else { return .refused(.unverifiable) }
        // No document text at bind or on the question path. Read only for the fixed
        // action, after confirming identity, grant, editability and a single caret.
        if case .failure(let reason) = recheck(prior) { return .refused(reason) }
        guard valid() else { return .refused(.stopped) }
        guard now() < deadline, var expected = access.units(in: prior.element, count: prior.count),
              expected.count == prior.count, now() < deadline,
              Self.isBoundary(prior.caret, in: expected) else { return .refused(.unverifiable) }
        // This array is for comparison only. The provider can only insert the enum literal.
        expected.insert(contentsOf: literal, at: prior.caret)
        // A range read can take time. Sample focus and selection again after it.
        switch recheck(prior) {
        case .failure(let reason): return .refused(reason)
        case .success(let focus):
            guard valid() else { return .refused(.stopped) }
            guard now() < deadline else { return .refused(.failed) }
            // No suspension or retry. After dispatch even a late success is uncertain.
            guard access.insert(command, into: focus.element), now() < deadline, valid() else { return .unconfirmed }
            var after = focus
            after.count = expected.count
            after.caret += literal.count
            guard case .success = recheck(after), valid(), now() < deadline,
                  access.units(in: focus.element, count: after.count) == expected,
                  now() < deadline, valid(), case .success = recheck(after), valid(), now() < deadline
            else { return .unconfirmed }
            return .typed
        }
    }

    func release() {
        binding = nil
        matchedApp = nil
    }
}

// MARK: - Production allowlist and native provider

extension ImageGuideTargetProfile {
    static let textEdit = Self(bundleIdentifier: "com.apple.TextEdit",
                               signingRequirement: "anchor apple and identifier \"com.apple.TextEdit\"",
                               name: "TextEdit", field: .documentTextArea)
}

extension ImageGuideSemanticTyping {
    convenience init() {
        self.init(profiles: [.textEdit], access: ImageGuideTextEditLive())
    }
}

/// Private so callers cannot attach a different profile list to native access.
@MainActor private final class ImageGuideTextEditLive: ImageGuideSemanticAccess {
    /// Each individual message is also bounded, including the one write.
    private static let timeout: Float = 0.25

    func foreground(_ pid: pid_t) -> (bundleIdentifier: String, regular: Bool)? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let bundle = app.bundleIdentifier else { return nil }
        return (bundle, app.activationPolicy == .regular)
    }

    func signed(_ pid: pid_t, as profile: ImageGuideTargetProfile) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(profile.signingRequirement as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
    }

    /// macOS 27.3 target check for TextEdit alone. The global check is not used,
    /// because it is also true when the user allowed only some other app. No
    /// prompt key and no all-apps target are passed, so this never asks. Before
    /// 27.3 there is no per-target check, and this refuses. The answer is
    /// advisory: a later refused Accessibility call still fails closed.
    func trusted(for profile: ImageGuideTargetProfile) -> Bool {
        guard #available(macOS 27.3, *) else { return false }
        let options = [Self.key(kAXTrustedCheckOptionTargetBundleIdentifier): profile.bundleIdentifier as CFString] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Both importer forms give the same constant.
    private static func key(_ name: CFString) -> CFString { name }
    private static func key(_ name: Unmanaged<CFString>) -> CFString { name.takeUnretainedValue() }

    func read(_ pid: pid_t, until deadline: ContinuousClock.Instant) -> ImageGuideTextRead? {
        let protected = NSAccessibility.Attribute.containsProtectedContent.rawValue
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, Self.timeout) == .success,
              let window = Self.element(app, kAXFocusedWindowAttribute, pid),
              let focused = Self.element(app, kAXFocusedUIElementAttribute, pid),
              let host = Self.element(focused, kAXWindowAttribute, pid),
              ContinuousClock.now < deadline,
              let windowProtected = Self.field(window, protected, as: Bool.self),
              let fieldProtected = Self.field(focused, protected, as: Bool.self),
              let windowRole = Self.field(window, kAXRoleAttribute, as: String.self),
              let windowSubrole = Self.field(window, kAXSubroleAttribute, as: String.self),
              let windowMain = Self.field(window, kAXMainAttribute, as: Bool.self),
              let hasFocus = Self.field(focused, kAXFocusedAttribute, as: Bool.self),
              let role = Self.field(focused, kAXRoleAttribute, as: String.self),
              let subrole = Self.field(focused, kAXSubroleAttribute, as: String.self),
              ContinuousClock.now < deadline else { return nil }
        let position = Self.geometry(window, kAXPositionAttribute, .cgPoint, CGPoint.zero)
        let size = Self.geometry(window, kAXSizeAttribute, .cgSize, CGSize.zero)
        var facts = ImageGuideTextFacts(
            windowRole: windowRole, windowSubrole: windowSubrole, windowMain: windowMain,
            windowFrame: position.flatMap { origin in size.map { CGRect(origin: origin, size: $0) } },
            document: nil, elementInWindow: CFEqual(host, window), elementFocused: hasFocus == true,
            elementRole: role, elementSubrole: subrole,
            protectedContent: windowProtected == true || fieldProtected == true,
            insertable: false, characters: nil, selection: nil, singleSelection: false)
        // Unsupported optional protection flags are not positive indications.
        // Errors fail above. Never ask a protected control for document metadata.
        if !facts.protectedContent, facts.elementFocused, facts.elementInWindow, role == kAXTextAreaRole, subrole == nil {
            var settable = DarwinBoolean(false)
            guard ContinuousClock.now < deadline, let document = Self.documentID(window),
                  let enabled = Self.field(focused, kAXEnabledAttribute, as: Bool.self),
                  let editable = Self.field(focused, kAXIsEditableAttribute, as: Bool.self),
                  let characters = Self.field(focused, kAXNumberOfCharactersAttribute, as: Int.self),
                  AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString, &settable) == .success,
                  ContinuousClock.now < deadline else { return nil }
            facts.document = document
            facts.insertable = settable.boolValue && enabled != false && editable != false
            facts.characters = characters
            let invalid = CFRange(location: -1, length: -1)
            guard let ranges = Self.field(focused, kAXSelectedTextRangesAttribute, as: [AnyObject].self),
                  let range = Self.geometry(focused, kAXSelectedTextRangeAttribute, .cfRange, invalid) else { return nil }
            facts.selection = NSRange(location: range.location, length: range.length)
            if let ranges, ranges.count == 1, let only = Self.decode(ranges[0], .cfRange, invalid) {
                facts.singleSelection = only.location == range.location && only.length == range.length
            }
        }
        return ImageGuideTextRead(facts: facts, window: window, element: focused)
    }

    func same(_ a: AnyObject, _ b: AnyObject) -> Bool { CFEqual(a, b) }

    func insert(_ command: ImageGuideTypeCommand, into element: AnyObject) -> Bool {
        guard CFGetTypeID(element) == AXUIElementGetTypeID() else { return false }
        let target = element as! AXUIElement
        return AXUIElementSetAttributeValue(target, kAXSelectedTextAttribute as CFString, command.rawValue as CFString) == .success
    }

    /// A length-checked, bounded plain-text read. No value setter, selection
    /// movement, attributed-text rewrite or fallback when range reads fail.
    func units(in element: AnyObject, count: Int) -> [UInt16]? {
        guard CFGetTypeID(element) == AXUIElementGetTypeID(),
              (0...ImageGuideSemanticTyping.maximumUnits).contains(count) else { return nil }
        if count == 0 { return [] }
        var range = CFRange(location: 0, length: count)
        var value: CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(element as! AXUIElement,
                  kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success,
              let string = value as? NSString, string.length == count else { return nil }
        var result = [UInt16](repeating: 0, count: count)
        string.getCharacters(&result, range: NSRange(location: 0, length: count))
        return result
    }

    /// An element of the same process, with the same time limit.
    private static func element(_ source: AXUIElement, _ attribute: String, _ pid: pid_t) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(source, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let found = value as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(found, &owner) == .success, owner == pid,
              AXUIElementSetMessagingTimeout(found, timeout) == .success else { return nil }
        return found
    }

    /// Nil on an error or a value of another type. `.some(nil)` if the element has no such value.
    private static func field<T>(_ source: AXUIElement, _ attribute: String, as type: T.Type) -> T?? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(source, attribute as CFString, &value) {
        case .success:
            guard let value else { return .some(nil) }
            guard let typed = value as? T else { return nil }
            return .some(typed)
        case .noValue, .attributeUnsupported: return .some(nil)
        default: return nil
        }
    }

    // A missing/unsupported document attribute is not proof that a window is unsaved.
    private static func documentID(_ window: AXUIElement) -> ImageGuideDocumentID?? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &value) {
        case .noValue: return .some(nil)
        case .success:
            guard let file = value as? String else { return nil }
            return .some(file.isEmpty ? nil : ImageGuideDocumentID(file))
        default: return nil
        }
    }

    private static func geometry<T>(_ source: AXUIElement, _ attribute: String, _ kind: AXValueType, _ empty: T) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(source, attribute as CFString, &value) == .success,
              let value else { return nil }
        return decode(value, kind, empty)
    }

    private static func decode<T>(_ value: AnyObject, _ kind: AXValueType, _ empty: T) -> T? {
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
