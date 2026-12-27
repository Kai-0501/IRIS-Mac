import AppKit
import XCTest
@testable import IRIS
@testable import ImageGuideCore

/// A scripted foreground app, defaulting to TextEdit. It records what would have been inserted. No test here
/// creates an Accessibility element, checks a permission or sends an event.
@MainActor final class FakeSemanticTarget: ImageGuideSemanticAccess {
    nonisolated static let bounds = CGRect(x: 120, y: 80, width: 640, height: 480)
    nonisolated static var blank: ImageGuideTextFacts {
        ImageGuideTextFacts(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", windowMain: true,
                            windowFrame: bounds, document: nil, elementInWindow: true, elementFocused: true,
                            elementRole: "AXTextArea", elementSubrole: nil, protectedContent: false, insertable: true,
                            characters: 0, selection: NSRange(location: 0, length: 0), singleSelection: true)
    }

    var bundle = ImageGuideTargetProfile.textEdit.bundleIdentifier
    var regular = true
    var running = true
    var signature = ImageGuideTargetProfile.textEdit.signingRequirement
    var grants: Set<String> = [ImageGuideTargetProfile.textEdit.bundleIdentifier]
    var allowed: Bool {
        get { grants.contains(bundle) }
        set { if newValue { grants.insert(bundle) } else { grants.remove(bundle) } }
    }
    private(set) var consentTargets: [String] = []
    var trustChecks: Int { consentTargets.count }
    private(set) var readOwners: [pid_t] = []
    var now = ContinuousClock.now
    var onInsert: (() -> Void)?
    var onConfirm: (() -> Void)?
    private(set) var confirmations = 0
    var facts = FakeSemanticTarget.blank
    var window = NSObject(), element = NSObject()
    var failRead = false
    var insertSucceeds = true
    let contents = NSMutableAttributedString(string: "")
    var failConfirmation = false
    var onSnapshot: (() -> Void)?
    var snapshotOverride: [UInt16]?
    private var awaitingConfirmation = false
    private(set) var rangeReads: [Int] = []

    func load(_ text: String, caret: Int, saved: Bool) {
        contents.setAttributedString(NSAttributedString(string: text))
        facts = Self.blank
        facts.document = saved ? ImageGuideDocumentID("fixture-a") : nil
        facts.characters = contents.length
        facts.selection = NSRange(location: caret, length: 0)
    }

    var onRead: (() -> Void)?
    private(set) var reads = 0, genuineChecks = 0
    private(set) var inserted: [String] = []

    func foreground(_ pid: pid_t) -> (bundleIdentifier: String, regular: Bool)? {
        genuineChecks += 1
        return running ? (bundle, regular) : nil
    }
    func signed(_ pid: pid_t, as profile: ImageGuideTargetProfile) -> Bool {
        profile.signingRequirement == signature
    }
    func trusted(for profile: ImageGuideTargetProfile) -> Bool {
        consentTargets.append(profile.bundleIdentifier)
        return grants.contains(profile.bundleIdentifier)
    }
    func read(_ pid: pid_t, until deadline: ContinuousClock.Instant) -> ImageGuideTextRead? {
        readOwners.append(pid)
        reads += 1
        onRead?()
        return failRead ? nil : ImageGuideTextRead(facts: facts, window: window, element: element)
    }
    func same(_ a: AnyObject, _ b: AnyObject) -> Bool { a === b }
    func insert(_ command: ImageGuideTypeCommand, into element: AnyObject) -> Bool {
        XCTAssertTrue(element === self.element)
        inserted.append(command.rawValue)
        guard insertSucceeds, let selection = facts.selection else { return false }
        XCTAssertEqual(selection.length, 0)
        contents.replaceCharacters(in: selection, with: command.rawValue)
        facts.characters = contents.length
        facts.selection = NSRange(location: selection.location + command.rawValue.utf16.count, length: 0)
        awaitingConfirmation = true
        onInsert?()
        return true
    }
    func units(in element: AnyObject, count: Int) -> [UInt16]? {
        XCTAssertTrue(element === self.element)
        rangeReads.append(count)
        if awaitingConfirmation {
            awaitingConfirmation = false
            confirmations += 1
            onConfirm?()
            return failConfirmation ? nil : Array(contents.string.utf16)
        }
        let snapshot = snapshotOverride ?? Array(contents.string.utf16)
        onSnapshot?()
        return snapshot
    }
}

/// The real session and the real typing rules over a scripted target. No model call.
@MainActor private final class TypingPillDriver: ImageGuidePillDriver {
    let target: FakeSemanticTarget
    let typing: ImageGuideSemanticTyping
    init(_ target: FakeSemanticTarget, profiles: [ImageGuideTargetProfile] = [.textEdit]) {
        self.target = target
        typing = ImageGuideSemanticTyping(profiles: profiles, access: target, now: { target.now })
    }
    convenience init() { self.init(FakeSemanticTarget()) }

    var accessProblem: String?
    /// What a model would propose. Never used to decide an action.
    var modelReply: String?
    var beforeAnswer: (() -> Void)?
    var captures = 0, reads = 0, listens = 0, answers = 0, binds = 0, inserts = 0, releases = 0, silences = 0
    var captureFinish: (@MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void)?
    var readFinish: (@MainActor (ImageGuideEvidence?) -> Void)?
    var voiceReport: (@MainActor (ImageGuideVoiceReport) -> Void)?

    func capture(owner: Int32, valid: @escaping @MainActor () -> Bool,
                 finish: @escaping @MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void) {
        captures += 1; captureFinish = finish
    }
    func recognize(_ image: CGImage, session: UUID, until limit: ContinuousClock.Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool {
        reads += 1; readFinish = finish; return true
    }
    func listen(until limit: ContinuousClock.Instant, report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
        listens += 1; voiceReport = report; report(.recording)
    }
    func answer(_ text: String, from evidence: ImageGuideEvidence) async -> String? {
        answers += 1
        beforeAnswer?()
        if case .match(let line) = evidence.answer(text) { return line }
        return modelReply
    }
    var typingApp: String? { typing.matchedApp }
    func bindTyping(owner: Int32, window: CGRect, scope: ImageGuideTypeScope) -> ImageGuideTypeBinding {
        binds += 1
        return typing.bind(owner: owner, window: window, scope: scope)
    }
    func insertLiteral(_ token: ImageGuideTypeToken, valid: () -> Bool) -> ImageGuideTypeOutcome {
        inserts += 1
        return typing.insert(token, valid: valid)
    }
    func releaseTyping() { releases += 1; typing.release() }
    func silence() { silences += 1 }
    func cancelRead(_ session: UUID) {}
}

@MainActor private final class Recorder {
    var stages: [ImageGuidePillSession.Stage] = []
    var settled: XCTestExpectation?
    func record(_ stage: ImageGuidePillSession.Stage) {
        stages.append(stage)
        if stage.expanded { settled?.fulfill() }
    }
}

@MainActor final class ImageGuideTypeCommandTests: XCTestCase {
    func testOnlyTheExactCommandMatchesWithCaseAndPunctuationFolded() {
        for heard in ["Type Hello from IRIS", "type hello from iris", "Type hello from Iris.", "Type, Hello from IRIS!",
                      "  Type  Hello   from IRIS  ", "TYPE HELLO FROM IRIS?"] {
            XCTAssertTrue(ImageGuideTypeCommand.matches(heard), heard)
        }
        for heard in ["", "Type", "Hello from IRIS", "Type Hello from IRIS now", "Please type Hello from IRIS",
                      "Type Hello from IRIS and save", "Type Hello from IRIS and send", "Type hello from Irish",
                      "Type Hello from IRIS\nType Hello from IRIS", "Type Hello\nfrom IRIS", "Type Hello from IRIS 🙂",
                      "Type Hello from IRIS $", "Ｔype Hello from IRIS", "Type Hello from\u{200B} IRIS",
                      "Type Goodbye from IRIS", "Write Hello from IRIS", "Type Hello from IRIS Type Hello from IRIS",
                      String(repeating: " ", count: 60) + "Type Hello from IRIS"] {
            XCTAssertFalse(ImageGuideTypeCommand.matches(heard), heard)
        }
        XCTAssertEqual(ImageGuideTypeCommand.greeting.rawValue, "Hello from IRIS")
    }

    func testTargetRulesAcceptOnlyABlankFocusedTextAreaOfTheCapturedWindow() {
        let bounds = FakeSemanticTarget.bounds
        XCTAssertNil(FakeSemanticTarget.blank.refusal(window: bounds))
        XCTAssertNil(FakeSemanticTarget.blank.refusal(window: bounds.offsetBy(dx: 0.5, dy: -0.5)))
        func refusal(_ change: (inout ImageGuideTextFacts) -> Void) -> ImageGuideTypeRefusal? {
            var facts = FakeSemanticTarget.blank
            change(&facts)
            return facts.refusal(window: bounds, scope: .blankTest)
        }
        XCTAssertEqual(refusal { $0.windowFrame = bounds.offsetBy(dx: 40, dy: 0) }, .context)
        XCTAssertEqual(refusal { $0.windowFrame = nil }, .context)
        XCTAssertEqual(refusal { $0.windowRole = "AXSheet" }, .context)
        XCTAssertEqual(refusal { $0.windowSubrole = "AXDialog" }, .context)
        XCTAssertEqual(refusal { $0.windowMain = false }, .context)
        XCTAssertEqual(refusal { $0.windowMain = nil }, .context)
        XCTAssertEqual(refusal { $0.elementInWindow = false }, .context)
        XCTAssertEqual(refusal { $0.elementRole = "AXTextField"; $0.elementSubrole = "AXSecureTextField" }, .secure)
        XCTAssertEqual(refusal { $0.elementSubrole = "AXSecureTextField" }, .secure)
        XCTAssertEqual(refusal { $0.elementRole = "AXTextField" }, .role)
        XCTAssertEqual(refusal { $0.elementRole = "AXWebArea" }, .role)
        XCTAssertEqual(refusal { $0.elementRole = nil }, .role)
        XCTAssertEqual(refusal { $0.elementSubrole = "AXSearchField" }, .role)
        XCTAssertEqual(refusal { $0.insertable = false }, .role)
        XCTAssertEqual(refusal { $0.characters = 1 }, .notBlank)
        XCTAssertEqual(refusal { $0.document = ImageGuideDocumentID("fixture-a") }, .notBlank)
        XCTAssertEqual(refusal { $0.characters = nil }, .context)
        XCTAssertEqual(refusal { $0.selection = nil }, .context)
        XCTAssertEqual(refusal { $0.selection = NSRange(location: 0, length: 1) }, .selection)
        XCTAssertEqual(refusal { $0.selection = NSRange(location: 2, length: 0) }, .selection)
        XCTAssertFalse(ImageGuideTextFacts.same(.zero, .zero))
        XCTAssertFalse(ImageGuideTextFacts.same(bounds, CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)))
    }
}

@MainActor final class ImageGuideTextEditTypingTests: XCTestCase {
    private var bounds: CGRect { FakeSemanticTarget.bounds }

    func testOneBindingTypesTheFixedLiteralOnceAndCannotBeReused() {
        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        guard case .bound(let token) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        XCTAssertEqual(typing.insert(token, valid: { true }), .typed)
        XCTAssertEqual(target.inserted, ["Hello from IRIS"])
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
        XCTAssertEqual(target.inserted.count, 1)
        XCTAssertEqual(target.reads, 5) // binding plus checks around both range reads
    }

    func testEveryOtherAppIsNeverReadOrTyped() {
        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        target.bundle = "org.example.Unlisted"
        XCTAssertEqual(typing.bind(owner: getpid() + 1, window: bounds), .unsupported)
        XCTAssertEqual(typing.bind(owner: getpid(), window: bounds), .unsupported)
        XCTAssertEqual(typing.bind(owner: 0, window: bounds), .unsupported)
        XCTAssertEqual(target.reads, 0)
        XCTAssertEqual(target.inserted, [])
    }

    func testMissingConsentOrAnAPIErrorRefusesBeforeAnyMutation() {
        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        target.allowed = false
        XCTAssertEqual(typing.bind(owner: getpid() + 1, window: bounds), .refused(.consent))
        XCTAssertEqual(target.reads, 0)
        target.allowed = true
        target.failRead = true
        XCTAssertEqual(typing.bind(owner: getpid() + 1, window: bounds), .refused(.failed))
        target.failRead = false

        guard case .bound(let first) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        target.allowed = false
        XCTAssertEqual(typing.insert(first, valid: { true }), .refused(.consent))
        target.allowed = true
        guard case .bound(let second) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        target.failRead = true // TextEdit timed out
        XCTAssertEqual(typing.insert(second, valid: { true }), .refused(.failed))
        target.failRead = false
        guard case .bound(let third) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        target.bundle = "org.example.Unlisted" // another app came forward with the same number
        XCTAssertEqual(typing.insert(third, valid: { true }), .refused(.target))
        XCTAssertEqual(target.inserted, [])
    }

    /// Consent is only asked about after the app is confirmed as TextEdit, is asked
    /// again right before the one write, and is never cached from the binding.
    func testTextEditConsentIsCheckedOnlyForTextEditAndAgainBeforeTheWrite() {
        let other = FakeSemanticTarget(), typingOther = ImageGuideSemanticTyping(profiles: [.textEdit], access: other)
        other.bundle = "org.example.Unlisted"
        XCTAssertEqual(typingOther.bind(owner: getpid() + 1, window: bounds), .unsupported)
        XCTAssertEqual(other.trustChecks, 0)

        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        guard case .bound(let token) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        XCTAssertEqual(target.trustChecks, 1)
        XCTAssertEqual(typing.insert(token, valid: { true }), .typed)
        XCTAssertEqual(target.trustChecks, 5)

        // Allowed at binding, withdrawn before the command: no recheck read, no write.
        guard case .bound(let revoked) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        let reads = target.reads
        target.allowed = false
        XCTAssertEqual(typing.insert(revoked, valid: { true }), .refused(.consent))
        XCTAssertEqual(target.reads, reads)
        XCTAssertEqual(target.inserted, ["Hello from IRIS"])
        // The used token stays used even once consent returns.
        target.allowed = true
        XCTAssertEqual(typing.insert(revoked, valid: { true }), .refused(.stopped))
        XCTAssertEqual(target.inserted.count, 1)
    }

    func testAChangedFocusWindowOrDocumentRefusesAtTheRecheck() {
        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        let changes: [(ImageGuideTypeRefusal, (FakeSemanticTarget) -> Void)] = [
            (.changed, { $0.element = NSObject() }),
            (.changed, { $0.window = NSObject() }),
            (.changed, { $0.facts.characters = 1 }),
            (.changed, { $0.facts.document = ImageGuideDocumentID("fixture-a") }),
            (.selection, { $0.facts.selection = NSRange(location: 0, length: 3) }),
            (.context, { $0.facts.windowFrame = CGRect(x: 0, y: 0, width: 300, height: 300) }),
            (.secure, { $0.facts.elementSubrole = "AXSecureTextField" })
        ]
        for (expected, change) in changes {
            target.facts = FakeSemanticTarget.blank
            guard case .bound(let token) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
            change(target)
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(expected))
            target.window = NSObject()
            target.element = NSObject()
        }
        XCTAssertEqual(target.inserted, [])
    }

    func testABlockedBindingNeverYieldsAToken() {
        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        target.facts.characters = 12
        XCTAssertEqual(typing.bind(owner: getpid() + 1, window: bounds, scope: .blankTest), .refused(.notBlank))
        target.facts = FakeSemanticTarget.blank
        target.facts.selection = NSRange(location: 0, length: 4)
        XCTAssertEqual(typing.bind(owner: getpid() + 1, window: bounds), .refused(.selection))
        target.facts = FakeSemanticTarget.blank
        target.facts.elementRole = "AXTextField"
        target.facts.elementSubrole = "AXSecureTextField"
        XCTAssertEqual(typing.bind(owner: getpid() + 1, window: bounds), .refused(.secure))
        XCTAssertEqual(target.inserted, [])
    }

    func testAnEndedSessionAtEitherCheckNeverTypes() {
        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        guard case .bound(let early) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        XCTAssertEqual(typing.insert(early, valid: { false }), .refused(.stopped))
        XCTAssertEqual(target.reads, 1)

        guard case .bound(let late) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        var valid = true
        target.onRead = { valid = false } // dismissed during the recheck read
        XCTAssertEqual(typing.insert(late, valid: { valid }), .refused(.stopped))
        XCTAssertEqual(target.inserted, [])
    }

    func testAnUncertainInsertionIsReportedAndNeverRetried() {
        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        target.insertSucceeds = false
        guard case .bound(let failed) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        XCTAssertEqual(typing.insert(failed, valid: { true }), .unconfirmed)
        XCTAssertEqual(typing.insert(failed, valid: { true }), .refused(.stopped))
        XCTAssertEqual(target.inserted.count, 1)

        target.insertSucceeds = true
        target.failConfirmation = true
        guard case .bound(let unread) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        XCTAssertEqual(typing.insert(unread, valid: { true }), .unconfirmed)
        XCTAssertEqual(target.inserted.count, 2)
    }

    func testRebindingOrReleaseInvalidatesTheOldToken() {
        let target = FakeSemanticTarget(), typing = ImageGuideSemanticTyping(profiles: [.textEdit], access: target)
        guard case .bound(let old) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        guard case .bound(let new) = typing.bind(owner: getpid() + 1, window: bounds) else { return XCTFail() }
        XCTAssertNotEqual(old, new)
        XCTAssertEqual(typing.insert(old, valid: { true }), .refused(.stopped))
        typing.release()
        XCTAssertEqual(typing.insert(new, valid: { true }), .refused(.stopped))
        XCTAssertEqual(target.inserted, [])
    }
}

/// These profiles exist only in tests. Both exercise the same binding, checks
/// and single fixed action as the production profile.
@MainActor final class ImageGuideSemanticProfileTests: XCTestCase {
    private let editor = ImageGuideTargetProfile(bundleIdentifier: "org.example.Editor", signingRequirement: "editor signer",
                                                 name: "Editor", field: .documentTextArea)
    private let journal = ImageGuideTargetProfile(bundleIdentifier: "org.example.Journal", signingRequirement: "journal signer",
                                                  name: "Journal", field: .documentTextArea)
    private var pid: pid_t { getpid() + 1 }
    private var bounds: CGRect { FakeSemanticTarget.bounds }

    private func make(_ target: FakeSemanticTarget, profile: ImageGuideTargetProfile) -> ImageGuideSemanticTyping {
        target.bundle = profile.bundleIdentifier
        target.signature = profile.signingRequirement
        target.grants = [profile.bundleIdentifier]
        return ImageGuideSemanticTyping(profiles: [editor, journal], access: target, now: { target.now })
    }

    func testEachOrdinaryAppBindsItsOwnPIDAndSpendsOneToken() {
        for profile in [editor, journal] {
            let target = FakeSemanticTarget(), typing = make(target, profile: profile)
            guard case .bound(let token) = typing.bind(owner: pid, window: bounds) else { return XCTFail() }
            XCTAssertEqual(typing.insert(token, valid: { true }), .typed)
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
            XCTAssertEqual(target.readOwners, Array(repeating: pid, count: 5))
            XCTAssertEqual(target.consentTargets, Array(repeating: profile.bundleIdentifier, count: 5))
            XCTAssertEqual(target.inserted, ["Hello from IRIS"])
            XCTAssertEqual(target.confirmations, 1)
        }
    }

    func testAnotherGrantDoesNotCoverTheTargetAtBindOrRecheck() {
        let target = FakeSemanticTarget(), typing = make(target, profile: editor)
        target.grants = [journal.bundleIdentifier]
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .refused(.consent))
        XCTAssertEqual(target.reads, 0)
        target.allowed = true
        guard case .bound(let token) = typing.bind(owner: pid, window: bounds) else { return XCTFail() }
        target.allowed = false
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.consent))
        XCTAssertEqual(target.consentTargets, Array(repeating: editor.bundleIdentifier, count: 3))
        XCTAssertEqual(target.reads, 1)
        XCTAssertTrue(target.inserted.isEmpty)
    }

    func testSystemUIWrongSignerAndUnlistedAppsStopBeforeConsent() {
        let target = FakeSemanticTarget(), typing = make(target, profile: editor)
        target.regular = false
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .unsupported)
        target.regular = true
        target.signature = journal.signingRequirement
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .unsupported)
        target.bundle = "com.apple.systemuiserver"
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .unsupported)
        XCTAssertTrue(target.consentTargets.isEmpty)
        XCTAssertEqual(target.reads, 0)
    }

    func testSamePIDCannotSwitchEvenToAnotherApprovedProfile() {
        let target = FakeSemanticTarget(), typing = make(target, profile: editor)
        guard case .bound(let token) = typing.bind(owner: pid, window: bounds) else { return XCTFail() }
        target.bundle = journal.bundleIdentifier
        target.signature = journal.signingRequirement
        target.allowed = true
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.target))
        XCTAssertEqual(target.consentTargets, [editor.bundleIdentifier])
        XCTAssertEqual(target.reads, 1)
        XCTAssertTrue(target.inserted.isEmpty)
    }

    func testNewFocusProtectionAndSignatureLossFailClosed() {
        let changes: [(ImageGuideTypeRefusal, (FakeSemanticTarget) -> Void)] = [
            (.changed, { $0.window = NSObject() }),
            (.changed, { $0.element = NSObject() }),
            (.secure, { $0.facts.elementSubrole = "AXSecureTextField" }),
            (.secure, { $0.facts.protectedContent = true }),
            (.context, { $0.facts.windowSubrole = "AXSystemDialog" }),
            (.target, { $0.signature = "different signer" }),
            (.target, { $0.regular = false })
        ]
        for (reason, change) in changes {
            let target = FakeSemanticTarget(), typing = make(target, profile: journal)
            guard case .bound(let token) = typing.bind(owner: pid, window: bounds) else { return XCTFail() }
            change(target)
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(reason))
            XCTAssertTrue(target.inserted.isEmpty)
        }
    }

    func testLateBindingAndLateRecheckCannotAuthorizeAnInsertion() {
        let target = FakeSemanticTarget(), typing = make(target, profile: journal)
        let late = { [unowned target] in target.now += .seconds(1) }
        target.onRead = late
        XCTAssertEqual(typing.bind(owner: pid, window: bounds), .refused(.failed))
        target.onRead = nil
        guard case .bound(let token) = typing.bind(owner: pid, window: bounds) else { return XCTFail() }
        target.onRead = late
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.failed))
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
        XCTAssertTrue(target.inserted.isEmpty)
    }

    func testLateMutationOrConfirmationIsUncertainAndNeverRetried() {
        for delayWrite in [true, false] {
            let target = FakeSemanticTarget(), typing = make(target, profile: editor)
            let late = { [unowned target] in target.now += .seconds(2) }
            if delayWrite { target.onInsert = late } else { target.onConfirm = late }
            guard case .bound(let token) = typing.bind(owner: pid, window: bounds) else { return XCTFail() }
            XCTAssertEqual(typing.insert(token, valid: { true }), .unconfirmed)
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
            XCTAssertEqual(target.inserted, ["Hello from IRIS"])
            XCTAssertEqual(target.confirmations, delayWrite ? 0 : 1)
        }
    }

    func testStaleSessionBeforeAndAfterDispatchHaveDifferentOutcomes() {
        let target = FakeSemanticTarget(), typing = make(target, profile: journal)
        var valid = true
        guard case .bound(let first) = typing.bind(owner: pid, window: bounds) else { return XCTFail() }
        target.onRead = { valid = false }
        XCTAssertEqual(typing.insert(first, valid: { valid }), .refused(.stopped))
        XCTAssertTrue(target.inserted.isEmpty)
        valid = true
        target.onRead = nil
        target.onInsert = { valid = false }
        guard case .bound(let second) = typing.bind(owner: pid, window: bounds) else { return XCTFail() }
        XCTAssertEqual(typing.insert(second, valid: { valid }), .unconfirmed)
        XCTAssertEqual(target.confirmations, 0)
        XCTAssertEqual(target.inserted.count, 1)
    }
}

@MainActor final class ImageGuidePillTypingTests: XCTestCase {
    private var typed: ImageGuidePillSession.Stage { .answer("Typed “Hello from IRIS”.") }

    private func shot() throws -> ImageGuidePillShot {
        let image = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        return ImageGuidePillShot(image: image, bounds: FakeSemanticTarget.bounds)
    }

    private func evidence(_ lines: [String]) throws -> ImageGuideEvidence {
        try XCTUnwrap(ImageGuideEvidence.reduce(count: lines.count) { (lines[$0], 1) })
    }

    /// One Fn session up to listening, or to its early stop.
    private func begin(_ driver: TypingPillDriver, _ session: ImageGuidePillSession, reading: ImageGuideEvidence?,
                       valid: @escaping () -> Bool = { true }) throws -> Recorder {
        let recorder = Recorder()
        session.start(owner: getpid() + 1, validSurface: valid, update: { recorder.record($0) }, close: {})
        driver.captureFinish?(.success(try shot()))
        driver.readFinish?(reading)
        return recorder
    }

    func testABlankTextEditWithNoReadingTypesOnceThenConfirmsAndStops() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: nil)
        XCTAssertEqual(recorder.stages, [.reading, .listening])
        XCTAssertEqual(driver.listens, 1)
        driver.voiceReport?(.heard("Type hello from Iris"))
        XCTAssertEqual(recorder.stages, [.reading, .listening, typed])
        XCTAssertEqual(driver.target.inserted, ["Hello from IRIS"])
        XCTAssertEqual(driver.answers, 0)
        XCTAssertGreaterThan(driver.silences, 0)
        // A repeated or late report is not a second command.
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(driver.target.inserted.count, 1)
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(recorder.stages.count, 3)
        XCTAssertEqual(driver.captures, 1)
        XCTAssertEqual(driver.listens, 1)
        session.cancel()
    }

    func testTheCommandAlsoActsWhenTheWindowShowsText() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: try evidence(["Helvetica", "Regular", "Untitled"]))
        driver.voiceReport?(.heard("Type, Hello from IRIS."))
        XCTAssertEqual(recorder.stages.last, typed)
        XCTAssertEqual(driver.target.inserted, ["Hello from IRIS"])
        XCTAssertEqual(driver.answers, 0)
        session.cancel()
    }

    func testUnarmedExactFinalBypassesQAAndAnOldRecordingCannotSpendTheNewBinding() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let reading = try evidence(["type hello from IRIS"])
        let old = try begin(driver, session, reading: reading)
        let late = try XCTUnwrap(driver.voiceReport)
        let current = try begin(driver, session, reading: reading)
        late(.heard("type hello from IRIS"))
        XCTAssertEqual(old.stages, [.reading, .listening])
        XCTAssertEqual(current.stages, [.reading, .listening])
        XCTAssertEqual(driver.inserts, 0)
        driver.voiceReport?(.heard("type hello from IRIS"))
        driver.voiceReport?(.heard("type hello from IRIS"))
        XCTAssertEqual(current.stages, [.reading, .listening, typed])
        XCTAssertEqual(driver.answers, 0)
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(driver.target.inserted, ["Hello from IRIS"])
    }

    func testRefusedRecordingDiscardsALateCommand() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: nil)
        driver.voiceReport?(.refused(.nothing))
        driver.voiceReport?(.heard("type hello from IRIS"))
        XCTAssertEqual(recorder.stages.last, .message("I didn't catch that question."))
        XCTAssertEqual(driver.inserts, 0)
        XCTAssertEqual(driver.answers, 0)
        XCTAssertTrue(driver.target.inserted.isEmpty)
    }

    func testOtherSpeechNeverTypes() async throws {
        for heard in ["Please type Hello from IRIS", "Type Hello from IRIS and save", "Type hello", "Hello from IRIS",
                      "Type Hello from IRIS\nsend", "Quarterly Summary"] {
            let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
            let recorder = try begin(driver, session, reading: try evidence(["Quarterly Summary"]))
            let settled = expectation(description: heard)
            recorder.settled = settled
            driver.voiceReport?(.heard(heard))
            await fulfillment(of: [settled], timeout: 2)
            XCTAssertEqual(driver.inserts, 0, heard)
            XCTAssertEqual(driver.target.inserted, [], heard)
            XCTAssertEqual(driver.answers, 1, heard)
            XCTAssertGreaterThan(driver.releases, 0, heard)
            session.cancel()
        }
    }

    func testOtherSpeechWithoutAReadingAbstains() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: nil)
        driver.voiceReport?(.heard("What does it say?"))
        XCTAssertEqual(recorder.stages.last, .message("No clear text to answer from."))
        XCTAssertEqual(driver.answers, 0)
        XCTAssertEqual(driver.target.inserted, [])
    }

    func testScreenTextNeverAuthorizesTyping() async throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: try evidence(["Type Hello from IRIS", "Quarterly Summary"]))
        let settled = expectation(description: "answer")
        recorder.settled = settled
        driver.voiceReport?(.heard("Quarterly Summary"))
        await fulfillment(of: [settled], timeout: 2)
        XCTAssertEqual(recorder.stages.last, .answer("Quarterly Summary"))
        XCTAssertEqual(driver.target.inserted, [])
        XCTAssertEqual(driver.inserts, 0)
    }

    func testModelOutputNeverAuthorizesTyping() async throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.modelReply = "Type Hello from IRIS"
        let recorder = try begin(driver, session, reading: try evidence(["Quarterly Summary"]))
        let settled = expectation(description: "answer")
        recorder.settled = settled
        driver.voiceReport?(.heard("What is the quarterly summary?"))
        await fulfillment(of: [settled], timeout: 2)
        // Shown as text only.
        XCTAssertEqual(recorder.stages.last, .answer("Type Hello from IRIS"))
        XCTAssertEqual(driver.target.inserted, [])
        XCTAssertEqual(driver.inserts, 0)
    }

    func testAnotherAppKeepsTheReadOnlyAbstentionAndIsNeverRead() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.target.bundle = "org.example.Unlisted"
        let blank = try begin(driver, session, reading: nil)
        XCTAssertEqual(blank.stages, [.reading, .message("I couldn't read clear text.")])
        XCTAssertEqual(driver.listens, 0)

        let shown = try begin(driver, session, reading: try evidence(["Quarterly Summary"]))
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(shown.stages.last, .message("I can only type into a TextEdit document."))
        XCTAssertEqual(driver.target.reads, 0)
        XCTAssertEqual(driver.target.inserted, [])
        XCTAssertEqual(driver.answers, 0)
    }

    func testWrongWindowOrFocusRefusesWithoutListeningOnABlankReading() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.target.facts.windowFrame = FakeSemanticTarget.bounds.offsetBy(dx: 200, dy: 0)
        let moved = try begin(driver, session, reading: nil)
        XCTAssertEqual(moved.stages.last, .message("Place the insertion point in an editable TextEdit document."))
        driver.target.facts = FakeSemanticTarget.blank
        driver.target.facts.elementInWindow = false
        let elsewhere = try begin(driver, session, reading: nil)
        XCTAssertEqual(elsewhere.stages.last, .message("Place the insertion point in an editable TextEdit document."))
        XCTAssertEqual(driver.listens, 0)
        XCTAssertEqual(driver.target.inserted, [])
    }

    func testAmbiguitySelectionSecureAndConsentRefusalsAreHonest() throws {
        let cases: [(String, (FakeSemanticTarget) -> Void)] = [
            ("Place the insertion point in an editable TextEdit document.", { $0.facts.characters = -1 }),
            ("Place the insertion point in an editable TextEdit document.", { $0.facts.elementFocused = false }),
            ("Clear the selection in TextEdit first.", { $0.facts.selection = NSRange(location: 0, length: 2) }),
            ("I won't type into that field.", { $0.facts.elementRole = "AXTextField"; $0.facts.elementSubrole = "AXSecureTextField" }),
            ("macOS hasn't allowed IRIS to type in TextEdit.", { $0.allowed = false })
        ]
        for (message, change) in cases {
            let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
            change(driver.target)
            let recorder = try begin(driver, session, reading: try evidence(["Some text"]))
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            XCTAssertEqual(recorder.stages.last, .message(message))
            XCTAssertEqual(driver.inserts, 0, message)
            XCTAssertEqual(driver.target.inserted, [], message)
            XCTAssertEqual(driver.answers, 0, message)
            session.cancel()
        }
    }

    /// Consent withdrawn during the Fn session: an honest refusal, and nothing typed.
    func testConsentWithdrawnBeforeTheCommandRefusesThroughTheSession() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: nil)
        XCTAssertEqual(recorder.stages, [.reading, .listening])
        driver.target.allowed = false
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(recorder.stages.last, .message("macOS hasn't allowed IRIS to type in TextEdit."))
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(driver.target.inserted, [])
        XCTAssertEqual(driver.target.trustChecks, 2)
    }

    /// No TextEdit consent and a blank window: refused before listening.
    func testNoConsentWithABlankReadingRefusesWithoutListening() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.target.allowed = false
        let recorder = try begin(driver, session, reading: nil)
        XCTAssertEqual(recorder.stages, [.reading, .message("macOS hasn't allowed IRIS to type in TextEdit.")])
        XCTAssertEqual(driver.listens, 0)
        XCTAssertEqual(driver.target.reads, 0)
        XCTAssertEqual(driver.target.inserted, [])
    }

    func testAFocusChangeDuringTheSessionRefuses() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: nil)
        driver.target.element = NSObject()
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(recorder.stages.last, .message("TextEdit changed. Nothing was typed."))
        XCTAssertEqual(driver.target.inserted, [])
    }

    func testCancellationAndAStaleSurfaceDiscardTheCommand() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let cancelled = try begin(driver, session, reading: nil)
        let report = driver.voiceReport
        session.cancel()
        report?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(cancelled.stages, [.reading, .listening])
        XCTAssertGreaterThan(driver.releases, 0)

        var valid = true
        let stale = try begin(driver, session, reading: nil, valid: { valid })
        valid = false // another app came forward, or the pill left the Space
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(stale.stages, [.reading, .listening])
        XCTAssertEqual(driver.inserts, 0)
        XCTAssertEqual(driver.target.inserted, [])
        session.cancel()
    }

    func testDismissalDuringTheFinalRecheckNeverTypes() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        var valid = true
        let recorder = try begin(driver, session, reading: nil, valid: { valid })
        driver.target.onRead = { valid = false }
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(driver.target.inserted, [])
        XCTAssertEqual(recorder.stages.last, .message("Stopped. Nothing was typed."))
    }

    func testAnErrorOrUncertainResultIsReportedOnceAndNotRetried() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let timedOut = try begin(driver, session, reading: nil)
        driver.target.failRead = true
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(timedOut.stages.last, .message("TextEdit didn't answer. Nothing was typed."))
        XCTAssertEqual(driver.target.inserted, [])

        driver.target.failRead = false
        driver.target.insertSucceeds = false
        let uncertain = try begin(driver, session, reading: nil)
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(uncertain.stages.last, .message("I couldn't confirm the typing. It was not retried."))
        XCTAssertEqual(driver.target.inserted.count, 1)
        session.cancel()
    }

    func testAFailedBindingWithNoReadingDoesNotListen() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.target.failRead = true
        let recorder = try begin(driver, session, reading: nil)
        XCTAssertEqual(recorder.stages, [.reading, .message("TextEdit didn't answer. Nothing was typed.")])
        XCTAssertEqual(driver.listens, 0)
    }

    func testDeniedSessionAccessNeverCapturesBindsOrListens() {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.accessProblem = "permission"
        let recorder = Recorder()
        session.start(owner: getpid() + 1, validSurface: { true }, update: { recorder.record($0) }, close: {})
        XCTAssertEqual(recorder.stages, [.message("permission")])
        XCTAssertEqual(driver.captures, 0)
        XCTAssertEqual(driver.binds, 0)
        XCTAssertEqual(driver.listens, 0)
        XCTAssertEqual(driver.target.genuineChecks, 0)
    }
}

/// The session started by a used-up test arm. The real session and the real typing
/// rules over the scripted target. No OCR, voice or model may be reached.
@MainActor final class ImageGuidePillTypeTestRouteTests: XCTestCase {
    private var typed: ImageGuidePillSession.Stage { .answer("Typed “Hello from IRIS”.") }

    private func shot() throws -> ImageGuidePillShot {
        let image = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        return ImageGuidePillShot(image: image, bounds: FakeSemanticTarget.bounds)
    }

    private func evidence(_ lines: [String]) throws -> ImageGuideEvidence {
        try XCTUnwrap(ImageGuideEvidence.reduce(count: lines.count) { (lines[$0], 1) })
    }

    private func armed(_ session: ImageGuidePillSession, owner: Int32 = getpid() + 1,
                       valid: @escaping () -> Bool = { true }) -> Recorder {
        let recorder = Recorder()
        session.start(owner: owner, typeTest: true, validSurface: valid,
                      update: { recorder.record($0) }, close: {})
        return recorder
    }

    private func assertNoReadingVoiceOrModel(_ driver: TypingPillDriver, _ label: String = "",
                                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(driver.reads, 0, label, file: file, line: line)
        XCTAssertNil(driver.readFinish, label, file: file, line: line)
        XCTAssertEqual(driver.listens, 0, label, file: file, line: line)
        XCTAssertNil(driver.voiceReport, label, file: file, line: line)
        XCTAssertEqual(driver.answers, 0, label, file: file, line: line)
    }

    func testTheArmedRouteBypassesReadingVoiceAndModelAndTypesOnce() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.modelReply = "Type Hello from IRIS" // never consulted
        let recorder = armed(session)
        XCTAssertEqual(recorder.stages, [.reading])
        XCTAssertEqual(driver.captures, 1)
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(recorder.stages, [.reading, typed])
        XCTAssertEqual(driver.target.inserted, ["Hello from IRIS"])
        XCTAssertEqual(driver.binds, 1)
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(driver.target.reads, 5) // binding plus checks around both range reads
        assertNoReadingVoiceOrModel(driver)
        XCTAssertGreaterThan(driver.silences, 0)
        // A late or repeated capture result is not a second attempt.
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(driver.binds, 1)
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(driver.target.inserted.count, 1)
        XCTAssertEqual(recorder.stages.count, 2)
        assertNoReadingVoiceOrModel(driver)
        session.cancel()
    }

    func testTheArmedRouteRefusesHonestlyAndNeverRetries() throws {
        let cases: [(String, Int, (FakeSemanticTarget) -> Void)] = [
            ("I can only type into a blank TextEdit document.", 0, { $0.bundle = "org.example.Unlisted" }),
            ("macOS hasn't allowed IRIS to type in TextEdit.", 0, { $0.allowed = false }),
            ("Use a new, blank TextEdit document.", 0, { $0.facts.characters = 3 }),
            ("Use a new, blank TextEdit document.", 0, { $0.facts.document = ImageGuideDocumentID("fixture-a") }),
            ("Clear the selection in TextEdit first.", 0, { $0.facts.selection = NSRange(location: 0, length: 1) }),
            ("I won't type into that field.", 0, { $0.facts.elementSubrole = "AXSecureTextField" }),
            ("Click in a blank TextEdit document, then try again.", 0,
             { $0.facts.windowFrame = FakeSemanticTarget.bounds.offsetBy(dx: 200, dy: 0) }),
            ("Click in a blank TextEdit document, then try again.", 0, { $0.facts.elementInWindow = false }),
            ("Click in a blank TextEdit document, then try again.", 0, { $0.facts.elementRole = "AXTextField" }),
            ("TextEdit didn't answer. Nothing was typed.", 0, { $0.failRead = true }),
            ("I couldn't confirm the typing. It was not retried.", 1, { $0.insertSucceeds = false }),
            ("I couldn't confirm the typing. It was not retried.", 1, { $0.failConfirmation = true })
        ]
        for (message, attempts, change) in cases {
            let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
            change(driver.target)
            let recorder = armed(session)
            driver.captureFinish?(.success(try shot()))
            driver.captureFinish?(.success(try shot()))
            XCTAssertEqual(recorder.stages, [.reading, .message(message)], message)
            XCTAssertEqual(driver.binds, 1, message)
            XCTAssertEqual(driver.inserts, attempts, message)
            XCTAssertEqual(driver.target.inserted.count, attempts, message)
            assertNoReadingVoiceOrModel(driver, message)
            session.cancel()
        }
    }

    func testAFocusChangeAtTheRecheckRefuses() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let target = driver.target
        target.onRead = { [unowned target] in if target.reads == 2 { target.element = NSObject() } }
        let recorder = armed(session)
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(recorder.stages.last, .message("TextEdit changed. Nothing was typed."))
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(target.inserted, [])
        assertNoReadingVoiceOrModel(driver)
    }

    func testAStaleCancelledOrDismissedSessionNeverTypes() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        var valid = true
        let stale = armed(session, valid: { valid })
        valid = false // another app came forward, or the pill left the Space
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(stale.stages, [.reading])
        XCTAssertEqual(driver.binds, 0)

        _ = armed(session)
        let late = driver.captureFinish
        session.cancel()
        late?(.success(try shot()))
        XCTAssertEqual(driver.binds, 0)

        var live = true, reads = 0
        driver.target.onRead = { reads += 1; if reads == 2 { live = false } }
        let dismissed = armed(session, valid: { live })
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(dismissed.stages.last, .message("Stopped. Nothing was typed."))
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(driver.target.inserted, [])
        assertNoReadingVoiceOrModel(driver)
        session.cancel()
    }

    func testTheArmedRouteKeepsEveryExistingGateBeforeTheCapture() throws {
        let denied = TypingPillDriver(), deniedSession = ImageGuidePillSession(driver: denied)
        denied.accessProblem = "permission"
        XCTAssertEqual(armed(deniedSession).stages, [.message("permission")])
        XCTAssertEqual(denied.captures, 0)

        let own = TypingPillDriver(), ownSession = ImageGuidePillSession(driver: own)
        XCTAssertEqual(armed(ownSession, owner: getpid()).stages, [.message("Switch to another app, then hold Fn.")])
        XCTAssertEqual(own.captures, 0)

        let hidden = TypingPillDriver(), hiddenSession = ImageGuidePillSession(driver: hidden)
        XCTAssertEqual(armed(hiddenSession, valid: { false }).stages, [.message("Switch to another app, then hold Fn.")])
        XCTAssertEqual(hidden.captures, 0)

        for (failure, message) in [(ImageGuidePillCaptureFailure.permission, "Allow IRIS Screen Recording in Settings."),
                                   (.ambiguous, "I can't identify one active window."),
                                   (.failed, "I couldn't read this window.")] {
            let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
            let recorder = armed(session)
            driver.captureFinish?(.failure(failure))
            XCTAssertEqual(recorder.stages, [.reading, .message(message)], message)
            XCTAssertEqual(driver.binds, 0, message)
            XCTAssertEqual(driver.inserts, 0, message)
            assertNoReadingVoiceOrModel(driver, message)
        }
        for driver in [denied, own, hidden] {
            XCTAssertEqual(driver.binds, 0)
            XCTAssertEqual(driver.target.genuineChecks, 0)
            assertNoReadingVoiceOrModel(driver)
        }
    }

    /// Without the arm, the same TextEdit session reads, listens, and a near miss
    /// is only a question, exactly as before.
    func testWithoutTheArmTheNormalRouteIsUnchanged() async throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = Recorder()
        session.start(owner: getpid() + 1, typeTest: false, validSurface: { true },
                      update: { recorder.record($0) }, close: {})
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(driver.binds, 1)
        XCTAssertEqual(driver.reads, 1)
        XCTAssertEqual(driver.inserts, 0) // binding alone never types
        driver.readFinish?(try evidence(["Quarterly Summary"]))
        XCTAssertEqual(recorder.stages, [.reading, .listening])
        XCTAssertEqual(driver.listens, 1)
        let settled = expectation(description: "question")
        recorder.settled = settled
        driver.voiceReport?(.heard("Type hello from Irish"))
        await fulfillment(of: [settled], timeout: 2)
        XCTAssertEqual(recorder.stages.last, .message("I couldn't find a clear answer."))
        XCTAssertEqual(driver.answers, 1)
        XCTAssertEqual(driver.inserts, 0)
        XCTAssertEqual(driver.target.inserted, [])
        session.cancel()
    }
}

// Synthetic provider shapes, not observed AX contracts or native signing rules.
extension ImageGuidePillTypingTests {
    func testOrdinaryControlsCanAnswerButCannotReceiveTheSpokenLiteral() async throws {
        let cases: [(String, (inout ImageGuideTextFacts) -> Void, String)] = [
            ("Finder", { $0.elementRole = "AXTextField"; $0.elementSubrole = "AXSearchField" },
             "Place the insertion point in an editable Finder document."),
            ("Safari", { $0.elementRole = "AXTextField"; $0.elementSubrole = "AXSecureTextField" },
             "I won't type into that field."),
            ("Notes", { $0.protectedContent = true; $0.characters = nil; $0.selection = nil },
             "I won't type into that field.")
        ]
        for (name, configure, refusal) in cases {
            let profile = ImageGuideTargetProfile(bundleIdentifier: "org.example." + name, signingRequirement: name,
                                                  name: name, field: .documentTextArea)
            let target = FakeSemanticTarget()
            target.bundle = profile.bundleIdentifier
            target.signature = name
            target.grants = [target.bundle]
            configure(&target.facts)
            let driver = TypingPillDriver(target, profiles: [profile])
            let session = ImageGuidePillSession(driver: driver)
            let reading = try evidence(["Quarterly Summary"]) // unrelated public fixture heading
            let question = try begin(driver, session, reading: reading)
            let answered = expectation(description: name)
            question.settled = answered
            driver.voiceReport?(.heard("Quarterly Summary"))
            await fulfillment(of: [answered], timeout: 2)
            XCTAssertEqual(question.stages.last, .answer("Quarterly Summary"), name)
            let command = try begin(driver, session, reading: reading)
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            XCTAssertEqual(command.stages.last, .message(refusal), name)
            XCTAssertEqual(target.consentTargets, [target.bundle, target.bundle], name)
            XCTAssertEqual(target.reads, 2, name)
            XCTAssertEqual(driver.answers, 1, name)
            XCTAssertEqual(driver.inserts, 0, name)
            XCTAssertTrue(target.inserted.isEmpty, name)
            session.cancel()
        }
    }

    func testClosedTargetCannotBeRevivedByADuplicateFinal() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: nil)
        let report = try XCTUnwrap(driver.voiceReport)
        driver.target.running = false
        report(.heard("Type Hello from IRIS"))
        driver.target.running = true
        report(.heard("Type Hello from IRIS"))
        XCTAssertEqual(recorder.stages, [.reading, .listening,
            .message("I can only type into a TextEdit document.")])
        XCTAssertEqual(driver.target.trustChecks, 1)
        XCTAssertEqual(driver.target.reads, 1)
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertTrue(driver.target.inserted.isEmpty)
    }

    func testConsentRestoredDuringSpeechCannotUpgradeADeniedBinding() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.target.allowed = false
        let recorder = try begin(driver, session, reading: try evidence(["Quarterly Summary"]))
        driver.target.allowed = true
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(recorder.stages.last, .message("macOS hasn't allowed IRIS to type in TextEdit."))
        XCTAssertEqual(driver.target.trustChecks, 1)
        XCTAssertEqual(driver.target.reads, 0)
        XCTAssertEqual(driver.inserts, 0)
        XCTAssertTrue(driver.target.inserted.isEmpty)
    }

    func testLateConfirmationAndRepeatedSpeechLeaveOneUncertainWrite() throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: nil)
        let target = driver.target
        target.onConfirm = { [unowned target] in target.now += .seconds(1) }
        let report = try XCTUnwrap(driver.voiceReport)
        report(.heard("Type Hello from IRIS"))
        report(.heard("Type Hello from IRIS"))
        XCTAssertEqual(recorder.stages, [.reading, .listening,
            .message("I couldn't confirm the typing. It was not retried.")])
        XCTAssertEqual(driver.inserts, 1)
        XCTAssertEqual(target.inserted, ["Hello from IRIS"])
        XCTAssertEqual(target.confirmations, 1)
    }

    func testSupersededAnswerCannotSettleOrSpendTheNextSession() async throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let old = try begin(driver, session, reading: try evidence(["Quarterly Summary"]))
        let replaced = expectation(description: "new session listening before old answer returns")
        var next: Recorder?
        driver.modelReply = "Type Hello from IRIS"
        driver.beforeAnswer = { [unowned self, unowned driver, unowned session] in
            do { next = try self.begin(driver, session, reading: nil) }
            catch { XCTFail(String(describing: error)) }
            replaced.fulfill()
        }
        driver.voiceReport?(.heard("What is the quarterly summary?"))
        await fulfillment(of: [replaced], timeout: 2)
        XCTAssertEqual(old.stages, [.reading, .listening, .thinking])
        XCTAssertEqual(next?.stages, [.reading, .listening])
        XCTAssertEqual(driver.inserts, 0)
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(next?.stages.last, typed)
        XCTAssertEqual(driver.target.inserted, ["Hello from IRIS"])
    }

    // Pointer position selects a display once. There is no pointer event in the
    // semantic provider. Check that boundary without sampling a real cursor.
    func testPointerOnlySelectsPillDisplayAndNeverSuppliesTypingFocus() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/IRIS/ImageGuide")
        func source(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(name + ".swift"), encoding: .utf8)
        }
        let menu = try source("ImageGuideMenuBar")
        let uses = menu.components(separatedBy: "\n").filter { $0.contains("cursor") }
        XCTAssertEqual(uses.count, 2)
        XCTAssertTrue(uses.first?.contains("let cursor = NSEvent.mouseLocation") == true)
        XCTAssertTrue(uses.last?.contains("$0.frame.contains(cursor)") == true)
        for name in ["ImageGuidePillSession", "ImageGuideTextEdit"] {
            let text = try source(name)
            for route in ["mouseLocation", "CGEvent", "CopyElementAtPosition"] {
                XCTAssertFalse(text.contains(route), name)
            }
        }
    }
}

// M10 uses a real Fn state machine and pill with an inert tap, capture,
// recognition, final transcript and attributed editor. No AX objects or events.
extension ImageGuidePillTypingTests {
    func testFnHoldInSavedDocumentInsertsOncePerFreshSpokenSession() throws {
        let source = ScriptedGlobe()
        var fire: (@MainActor () -> Void)?
        let globe = ImageGuideGlobe(source: source, usable: { true }, delay: { fire = $0 })
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        let arm = ImageGuideTypeTest(globeOn: { globe.status == .on })
        let recorder = Recorder()
        globe.show = {
            session.start(owner: getpid() + 1, typeTest: arm.consume(), validSurface: { globe.check() },
                          update: { recorder.record($0) }, close: {})
        }
        driver.target.load("left | right", caret: 5, saved: true)
        globe.turnOn()
        defer { globe.turnOff(); session.cancel() }
        for turn in 1...2 {
            source.flags = .maskSecondaryFn
            source.report?(.down(alone: true))
            XCTAssertEqual(driver.captures, turn - 1)
            fire?()
            source.flags = []
            source.report?(.up)
            XCTAssertEqual(driver.captures, turn)
            driver.captureFinish?(.success(try shot()))
            driver.readFinish?(try evidence(["Public heading"]))
            XCTAssertEqual(recorder.stages.last, .listening)
            XCTAssertEqual(driver.target.rangeReads.count, (turn - 1) * 2)
            let speak = try XCTUnwrap(driver.voiceReport)
            speak(.heard("Type Hello from IRIS"))
            speak(.heard("Type Hello from IRIS"))
            XCTAssertEqual(driver.target.contents.string, "left " + String(repeating: "Hello from IRIS", count: turn) + "| right")
            XCTAssertEqual(driver.target.facts.selection, NSRange(location: 5 + turn * 15, length: 0))
            XCTAssertEqual(driver.target.inserted.count, turn)
            XCTAssertEqual(driver.target.confirmations, turn)
        }
        XCTAssertEqual(recorder.stages, [.reading, .listening, typed, .reading, .listening, typed])
        XCTAssertEqual(driver.answers, 0)
    }

    func testSavedAndUnsavedStartMiddleEndPreserveUTF16AndAttributedRuns() throws {
        let left = "👩🏽‍💻 e\u{301}\r\n", right = "漢字 🇸🇬 Hello from IRIS"
        for saved in [false, true] {
            for (prefix, suffix) in [("", ""), ("", left + right), (left, right), (left + right, "")] {
                let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
                let target = driver.target, caret = prefix.utf16.count
                target.load(prefix + suffix, caret: caret, saved: saved)
                let head = NSRange(location: 0, length: caret)
                let tail = NSRange(location: caret, length: suffix.utf16.count)
                target.contents.addAttribute(.underlineStyle, value: 1, range: head)
                target.contents.addAttribute(.kern, value: 3, range: tail)
                let beforeHead = target.contents.attributedSubstring(from: head)
                let beforeTail = target.contents.attributedSubstring(from: tail)
                let recorder = try begin(driver, session, reading: nil)
                XCTAssertEqual(target.rangeReads, [])
                driver.voiceReport?(.heard("Type Hello from IRIS"))
                XCTAssertEqual(recorder.stages, [.reading, .listening, typed])
                let expected = prefix + "Hello from IRIS" + suffix
                XCTAssertEqual(Array(target.contents.string.utf16), Array(expected.utf16))
                XCTAssertEqual(target.rangeReads, [expected.utf16.count - 15, expected.utf16.count])
                XCTAssertEqual(target.facts.selection, NSRange(location: caret + 15, length: 0))
                XCTAssertEqual(target.contents.attributedSubstring(from: head), beforeHead)
                let moved = NSRange(location: caret + 15, length: tail.length)
                XCTAssertEqual(target.contents.attributedSubstring(from: moved), beforeTail)
                XCTAssertEqual(driver.answers, 0)
                session.cancel()
            }
        }
    }

    func testExistingDocumentQuestionNeverReadsAXTextOrChangesSelection() async throws {
        let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.target.load("other content", caret: 3, saved: true)
        let recorder = try begin(driver, session, reading: try evidence(["Public heading"]))
        let answered = expectation(description: "deterministic lookup")
        recorder.settled = answered
        driver.voiceReport?(.heard("Public heading"))
        await fulfillment(of: [answered], timeout: 2)
        XCTAssertEqual(recorder.stages, [.reading, .listening, .thinking, .answer("Public heading")])
        XCTAssertTrue(driver.target.rangeReads.isEmpty)
        XCTAssertTrue(driver.target.inserted.isEmpty)
        XCTAssertEqual(driver.target.facts.selection, NSRange(location: 3, length: 0))
        session.cancel()
    }

    func testUnsafeExistingDocumentNeverYieldsTextOrAWriteEvenIfRestored() throws {
        let cases: [(FakeSemanticTarget) -> Void] = [
            { $0.allowed = false }, { $0.facts.elementFocused = false }, { $0.facts.elementInWindow = false },
            { $0.facts.elementSubrole = "AXSecureTextField" }, { $0.facts.protectedContent = true },
            { $0.facts.insertable = false }, { $0.facts.singleSelection = false }, { $0.facts.selection = nil },
            { $0.facts.selection = NSRange(location: 2, length: 1) },
            { $0.facts.selection = NSRange(location: NSNotFound, length: 0) },
            { $0.facts.selection = NSRange(location: -1, length: 0) },
            { $0.facts.selection = NSRange(location: 7, length: 0) }
        ]
        for change in cases {
            let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
            let target = driver.target
            target.load("abcdef", caret: 2, saved: true)
            change(target)
            let recorder = try begin(driver, session, reading: try evidence(["Public heading"]))
            target.allowed = true
            target.load("abcdef", caret: 2, saved: true)
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            guard case .message = recorder.stages.last else { return XCTFail() }
            XCTAssertEqual(driver.inserts, 0)
            XCTAssertEqual(driver.answers, 0)
            XCTAssertEqual(target.contents.string, "abcdef")
            XCTAssertTrue(target.rangeReads.isEmpty)
            XCTAssertTrue(target.inserted.isEmpty)
            session.cancel()
        }
    }

    func testChangedTargetOrCaretDuringSpeechOrRangeReadCannotRetarget() throws {
        let changes: [(FakeSemanticTarget) -> Void] = [
            { $0.facts.selection = NSRange(location: 4, length: 0) },
            { $0.facts.selection = NSRange(location: 2, length: 2) },
            { $0.facts.singleSelection = false }, { $0.facts.elementFocused = false },
            { $0.element = NSObject() }, { $0.window = NSObject() }, { $0.running = false },
            { $0.facts.document = ImageGuideDocumentID("fixture-b") }, { $0.facts.document = nil },
            { $0.facts.characters = 5 }, { $0.facts.protectedContent = true },
            { $0.allowed = false }, { $0.facts.insertable = false }
        ]
        for duringRead in [false, true] {
            for change in changes {
                let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
                let target = driver.target
                target.load("abcdef", caret: 2, saved: true)
                let recorder = try begin(driver, session, reading: nil)
                if duringRead { target.onSnapshot = { [unowned target] in change(target) } }
                else { change(target) }
                driver.voiceReport?(.heard("Type Hello from IRIS"))
                driver.voiceReport?(.heard("Type Hello from IRIS"))
                guard case .message = recorder.stages.last else { return XCTFail() }
                XCTAssertEqual(target.rangeReads, duringRead ? [6] : [])
                XCTAssertTrue(target.inserted.isEmpty)
                XCTAssertEqual(target.contents.string, "abcdef")
                XCTAssertEqual(driver.inserts, 1)
                session.cancel()
            }
        }
    }

    func testSplitGraphemesMalformedShortOversizeOrLateSnapshotsRefuse() throws {
        let cases: [(String, Int, (FakeSemanticTarget) -> Void)] = [
            ("🙂", 1, { _ in }), ("e\u{301}", 1, { _ in }), ("👩‍💻", 2, { _ in }),
            ("a\r\nb", 2, { _ in }), ("🇸🇬", 2, { _ in }), ("a🙂b", 2, { _ in }),
            ("a", 1, { $0.snapshotOverride = [0xD800] }), ("ab", 1, { $0.snapshotOverride = [97] }),
            ("ab", 1, { $0.facts.characters = Int.max }),
            ("ab", 1, { target in target.onSnapshot = { [unowned target] in target.now += .seconds(1) } })
        ]
        for (text, caret, change) in cases {
            let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
            let target = driver.target
            target.load(text, caret: caret, saved: false)
            change(target)
            let recorder = try begin(driver, session, reading: nil)
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            XCTAssertEqual(recorder.stages.last,
                           .message("I couldn't verify the text and insertion point. Nothing was typed."), text)
            XCTAssertTrue(target.inserted.isEmpty, text)
            XCTAssertEqual(target.contents.string, text)
            if target.facts.characters == Int.max { XCTAssertTrue(target.rangeReads.isEmpty) }
            session.cancel()
        }
    }

    func testExactReadbackRejectsCorruptionMisplacementAndLostContextWithoutRetry() throws {
        let changes: [(FakeSemanticTarget) -> Void] = [
            { $0.contents.replaceCharacters(in: NSRange(location: 0, length: 1), with: "X") },
            { $0.contents.replaceCharacters(in: NSRange(location: 2, length: 1), with: "J") },
            { $0.contents.replaceCharacters(in: NSRange(location: 17, length: 1), with: "Z") },
            { $0.contents.mutableString.setString("Hello from IRISabcd") },
            { $0.facts.characters = 18 }, { $0.facts.selection = NSRange(location: 2, length: 0) },
            { $0.facts.selection = NSRange(location: 2, length: 15) },
            { $0.allowed = false }, { $0.window = NSObject() }, { $0.facts.protectedContent = true },
            { $0.failConfirmation = true },
            { target in target.onConfirm = { [unowned target] in target.element = NSObject() } }
        ]
        for change in changes {
            let driver = TypingPillDriver(), session = ImageGuidePillSession(driver: driver)
            let target = driver.target
            target.load("abcd", caret: 2, saved: true)
            target.onInsert = { [unowned target] in change(target) }
            let recorder = try begin(driver, session, reading: nil)
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            XCTAssertEqual(recorder.stages, [.reading, .listening,
                .message("I couldn't confirm the typing. It was not retried.")])
            XCTAssertEqual(target.inserted, ["Hello from IRIS"])
            XCTAssertEqual(driver.inserts, 1)
            session.cancel()
        }
    }
}

// M11. A made-up second app listed beside TextEdit, through the same session,
// checks and one write. It says nothing about how any real app behaves.
extension ImageGuidePillTypingTests {
    private static var drafts: ImageGuideTargetProfile {
        ImageGuideTargetProfile(bundleIdentifier: "org.example.Drafts", signingRequirement: "drafts signer",
                                name: "Drafts", field: .savedDocumentTextArea)
    }

    private func draftsDriver(_ text: String, caret: Int) -> TypingPillDriver {
        let target = FakeSemanticTarget()
        target.bundle = Self.drafts.bundleIdentifier
        target.signature = Self.drafts.signingRequirement
        target.grants = [Self.drafts.bundleIdentifier]
        target.load(text, caret: caret, saved: true)
        return TypingPillDriver(target, profiles: [.textEdit, Self.drafts])
    }

    func testASecondProfileInsertsOnceInsideItsExistingText() throws {
        let left = "👩🏽‍💻 e\u{301}\r\n", right = "| 漢字 🇸🇬"
        let caret = left.utf16.count, count = (left + right).utf16.count
        let driver = draftsDriver(left + right, caret: caret), session = ImageGuidePillSession(driver: driver)
        let recorder = try begin(driver, session, reading: nil)
        XCTAssertTrue(driver.target.rangeReads.isEmpty)
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(recorder.stages, [.reading, .listening, typed])
        XCTAssertEqual(Array(driver.target.contents.string.utf16), Array((left + "Hello from IRIS" + right).utf16))
        XCTAssertEqual(driver.target.facts.selection, NSRange(location: caret + 15, length: 0))
        XCTAssertEqual(driver.target.rangeReads, [count, count + 15])
        XCTAssertEqual(driver.target.inserted, ["Hello from IRIS"])
        XCTAssertEqual(driver.inserts, 1)
        // TextEdit's grant is never asked about for another app.
        XCTAssertEqual(driver.target.consentTargets, Array(repeating: "org.example.Drafts", count: 5))
        session.cancel()
    }

    func testASecondProfileRefusesEveryUnsafeBindingAndNamesItsOwnApp() throws {
        let place = "Place the insertion point in an editable Drafts document."
        let unsupported = "I can only type into a TextEdit document."
        let cases: [(String, Int, (FakeSemanticTarget) -> Void)] = [
            (unsupported, 0, { $0.bundle = "org.example.Unlisted" }),
            (unsupported, 0, { $0.signature = ImageGuideTargetProfile.textEdit.signingRequirement }),
            (unsupported, 0, { $0.regular = false }),
            ("macOS hasn't allowed IRIS to type in Drafts.", 0,
             { $0.grants = [ImageGuideTargetProfile.textEdit.bundleIdentifier] }),
            ("Drafts didn't answer. Nothing was typed.", 1, { $0.failRead = true }),
            ("I won't type into that field.", 1, { $0.facts.elementSubrole = "AXSecureTextField" }),
            ("I won't type into that field.", 1, { $0.facts.protectedContent = true }),
            (place, 1, { $0.facts.elementRole = "AXTextField" }),
            (place, 1, { $0.facts.elementRole = "AXTextField"; $0.facts.elementSubrole = "AXSearchField" }),
            (place, 1, { $0.facts.elementRole = "AXWebArea" }),
            (place, 1, { $0.facts.insertable = false }),
            (place, 1, { $0.facts.elementFocused = false }),
            (place, 1, { $0.facts.elementInWindow = false }),
            ("Clear the selection in Drafts first.", 1, { $0.facts.selection = NSRange(location: 2, length: 1) }),
            ("Clear the selection in Drafts first.", 1, { $0.facts.singleSelection = false }),
            // This shape needs a document identity. TextEdit's shape does not.
            ("I couldn't verify the text and insertion point. Nothing was typed.", 1, { $0.facts.document = nil })
        ]
        for (index, (message, reads, change)) in cases.enumerated() {
            let driver = draftsDriver("abcdef", caret: 2), session = ImageGuidePillSession(driver: driver)
            change(driver.target)
            let recorder = try begin(driver, session, reading: try evidence(["Public heading"]))
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            XCTAssertEqual(recorder.stages.last, .message(message), "case \(index)")
            XCTAssertEqual(driver.target.reads, reads, "case \(index)")
            XCTAssertTrue(driver.target.rangeReads.isEmpty, "case \(index)")
            XCTAssertTrue(driver.target.inserted.isEmpty, "case \(index)")
            XCTAssertEqual(driver.inserts, 0, "case \(index)")
            XCTAssertEqual(driver.answers, 0, "case \(index)")
            session.cancel()
        }
    }

    func testASecondProfileRefusesChangesDuringSpeechOrTheRangeRead() throws {
        let changed = "Drafts changed. Nothing was typed.", target = "I can only type into a Drafts document."
        let cases: [(String, (FakeSemanticTarget) -> Void)] = [
            (changed, { $0.facts.selection = NSRange(location: 4, length: 0) }),
            (changed, { $0.facts.characters = 5 }),
            (changed, { $0.facts.document = ImageGuideDocumentID("fixture-b") }),
            (changed, { $0.element = NSObject() }),
            (changed, { $0.window = NSObject() }),
            ("macOS hasn't allowed IRIS to type in Drafts.", { $0.allowed = false }),
            ("I won't type into that field.", { $0.facts.protectedContent = true }),
            (target, { $0.running = false }),
            // TextEdit is also supported and allowed, but this session never bound it.
            (target, { $0.bundle = ImageGuideTargetProfile.textEdit.bundleIdentifier
                       $0.signature = ImageGuideTargetProfile.textEdit.signingRequirement
                       $0.allowed = true })
        ]
        for duringRead in [false, true] {
            for (index, (message, change)) in cases.enumerated() {
                let driver = draftsDriver("abcdef", caret: 2), session = ImageGuidePillSession(driver: driver)
                let app = driver.target
                let recorder = try begin(driver, session, reading: nil)
                if duringRead { app.onSnapshot = { [unowned app] in change(app) } } else { change(app) }
                driver.voiceReport?(.heard("Type Hello from IRIS"))
                driver.voiceReport?(.heard("Type Hello from IRIS"))
                XCTAssertEqual(recorder.stages.last, .message(message), "case \(index) \(duringRead)")
                XCTAssertEqual(app.rangeReads, duringRead ? [6] : [], "case \(index) \(duringRead)")
                XCTAssertTrue(app.inserted.isEmpty, "case \(index) \(duringRead)")
                XCTAssertEqual(app.contents.string, "abcdef", "case \(index) \(duringRead)")
                XCTAssertEqual(driver.inserts, 1, "case \(index) \(duringRead)")
                session.cancel()
            }
        }
    }

    func testASecondProfileRefusesMalformedTextAndNeverRetriesAnUnconfirmedWrite() throws {
        let malformed: [(String, Int, [UInt16]?)] = [
            ("🙂", 1, nil), ("e\u{301}", 1, nil), ("a", 1, [0xD800]), ("ab", 1, [97])
        ]
        for (text, caret, snapshot) in malformed {
            let driver = draftsDriver(text, caret: caret), session = ImageGuidePillSession(driver: driver)
            driver.target.snapshotOverride = snapshot
            let recorder = try begin(driver, session, reading: nil)
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            XCTAssertEqual(recorder.stages.last,
                           .message("I couldn't verify the text and insertion point. Nothing was typed."), text)
            XCTAssertTrue(driver.target.inserted.isEmpty, text)
            session.cancel()
        }
        let unconfirmed: [(FakeSemanticTarget) -> Void] = [
            { $0.insertSucceeds = false }, { $0.failConfirmation = true },
            { target in target.onInsert = { [unowned target] in
                target.contents.replaceCharacters(in: NSRange(location: 0, length: 1), with: "X") } },
            { target in target.onInsert = { [unowned target] in
                target.facts.selection = NSRange(location: 2, length: 0) } },
            { target in target.onInsert = { [unowned target] in target.allowed = false } }
        ]
        for (index, change) in unconfirmed.enumerated() {
            let driver = draftsDriver("abcd", caret: 2), session = ImageGuidePillSession(driver: driver)
            change(driver.target)
            let recorder = try begin(driver, session, reading: nil)
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            driver.voiceReport?(.heard("Type Hello from IRIS"))
            XCTAssertEqual(recorder.stages.last,
                           .message("I couldn't confirm the typing. It was not retried."), "case \(index)")
            XCTAssertEqual(driver.target.inserted, ["Hello from IRIS"], "case \(index)")
            session.cancel()
        }
    }

    /// The arm's button promises TextEdit only. A repeated profile is ambiguous.
    func testTheTestArmAndARepeatedProfileStopBeforeConsentOrReads() {
        let armed = draftsDriver("", caret: 0)
        XCTAssertEqual(armed.typing.bind(owner: getpid() + 1, window: FakeSemanticTarget.bounds, scope: .blankTest), .unsupported)
        let repeated = TypingPillDriver(armed.target, profiles: [Self.drafts, Self.drafts])
        XCTAssertEqual(repeated.typing.bind(owner: getpid() + 1, window: FakeSemanticTarget.bounds), .unsupported)
        XCTAssertNil(armed.typing.matchedApp)
        XCTAssertTrue(armed.target.consentTargets.isEmpty)
        XCTAssertEqual(armed.target.reads, 0)
    }
}

// M11, second attempt. Script Editor is on HOLD. The identity and facts below were
// observed by the owner on one saved, comment-only document. The candidate profile
// exists only here. Production does not list it, and the source guard checks that.
extension ImageGuidePillTypingTests {
    private static var scriptEditorCandidate: ImageGuideTargetProfile {
        ImageGuideTargetProfile(bundleIdentifier: "com.apple.ScriptEditor2",
                                signingRequirement: "identifier \"com.apple.ScriptEditor2\" and anchor apple",
                                name: "Script Editor", field: .savedDocumentTextArea)
    }

    /// Both apps are allowed, so a refusal is never only a missing grant.
    private func scriptEditorTarget() -> FakeSemanticTarget {
        let target = FakeSemanticTarget()
        target.bundle = Self.scriptEditorCandidate.bundleIdentifier
        target.signature = Self.scriptEditorCandidate.signingRequirement
        target.grants = [target.bundle, ImageGuideTargetProfile.textEdit.bundleIdentifier]
        target.load("-- left | right", caret: 8, saved: true)
        return target
    }

    /// With the production list, a genuine, allowed Script Editor stops before
    /// consent or any read, on the spoken route and on the test arm.
    func testHeldScriptEditorIsNeverAskedAboutReadOrTyped() throws {
        let driver = TypingPillDriver(scriptEditorTarget()), session = ImageGuidePillSession(driver: driver)
        let blank = try begin(driver, session, reading: nil)
        XCTAssertEqual(blank.stages, [.reading, .message("I couldn't read clear text.")])
        XCTAssertEqual(driver.listens, 0)

        let spoken = try begin(driver, session, reading: try evidence(["Public heading"]))
        driver.voiceReport?(.heard("Type Hello from IRIS"))
        XCTAssertEqual(spoken.stages.last, .message("I can only type into a TextEdit document."))

        let armed = Recorder()
        session.start(owner: getpid() + 1, typeTest: true, validSurface: { true },
                      update: { armed.record($0) }, close: {})
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(armed.stages.last, .message("I can only type into a blank TextEdit document."))

        XCTAssertTrue(driver.target.consentTargets.isEmpty)
        XCTAssertEqual(driver.target.reads, 0)
        XCTAssertTrue(driver.target.rangeReads.isEmpty)
        XCTAssertEqual(driver.inserts, 0)
        XCTAssertEqual(driver.answers, 0)
        XCTAssertEqual(driver.target.contents.string, "-- left | right")
        session.cancel()
    }

    /// Why it is held. Another text area in the same window that reports the same
    /// facts binds just as well. Focus moving after the bind is caught, but a bind
    /// that starts in the wrong area is not. Change this test only together with a
    /// field shape that can identify the source field.
    func testObservedScriptEditorFactsDoNotIdentifyTheSourceField() {
        let target = scriptEditorTarget(), source = target.element, otherArea = NSObject()
        let typing = ImageGuideSemanticTyping(profiles: [.textEdit, Self.scriptEditorCandidate], access: target)
        guard case .bound(_) = typing.bind(owner: getpid() + 1, window: FakeSemanticTarget.bounds) else { return XCTFail() }
        target.element = otherArea
        guard case .bound(let token) = typing.bind(owner: getpid() + 1, window: FakeSemanticTarget.bounds) else {
            return XCTFail()
        }
        target.element = source
        XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.changed))
        XCTAssertTrue(target.inserted.isEmpty)
    }

    /// The bounds that already work, kept for when the source field can be identified.
    func testScriptEditorCandidateRefusesAnotherAppSignerFieldOrUnsavedDocument() {
        let cases: [(ImageGuideTypeBinding, Int, (FakeSemanticTarget) -> Void)] = [
            (.unsupported, 0, { $0.bundle = "com.apple.ScriptEditor" }),
            (.unsupported, 0, { $0.bundle = "com.apple.Terminal" }),
            (.unsupported, 0, { $0.signature = ImageGuideTargetProfile.textEdit.signingRequirement }),
            (.unsupported, 0, { $0.regular = false }),
            (.refused(.consent), 0, { $0.grants = [ImageGuideTargetProfile.textEdit.bundleIdentifier] }),
            (.refused(.unverifiable), 1, { $0.facts.document = nil }),
            (.refused(.context), 1, { $0.facts.windowSubrole = "AXDialog" }),
            (.refused(.context), 1, { $0.facts.windowMain = false }),
            (.refused(.context), 1, { $0.facts.elementInWindow = false }),
            (.refused(.role), 1, { $0.facts.elementRole = "AXTextField" }),
            (.refused(.role), 1, { $0.facts.elementSubrole = "AXSearchField" }),
            (.refused(.role), 1, { $0.facts.insertable = false }),
            (.refused(.secure), 1, { $0.facts.protectedContent = true }),
            (.refused(.selection), 1, { $0.facts.selection = NSRange(location: 3, length: 4) })
        ]
        for (index, (expected, reads, change)) in cases.enumerated() {
            let target = scriptEditorTarget()
            let typing = ImageGuideSemanticTyping(profiles: [.textEdit, Self.scriptEditorCandidate], access: target)
            change(target)
            XCTAssertEqual(typing.bind(owner: getpid() + 1, window: FakeSemanticTarget.bounds), expected, "case \(index)")
            XCTAssertEqual(target.reads, reads, "case \(index)")
            XCTAssertTrue(target.rangeReads.isEmpty, "case \(index)")
            XCTAssertTrue(target.inserted.isEmpty, "case \(index)")
        }
        let target = scriptEditorTarget()
        let typing = ImageGuideSemanticTyping(profiles: [.textEdit, Self.scriptEditorCandidate], access: target)
        XCTAssertEqual(typing.bind(owner: getpid() + 1, window: FakeSemanticTarget.bounds, scope: .blankTest), .unsupported)
        XCTAssertEqual(target.reads, 0)
    }

    /// A failed write is not repeated, and nothing else is tried in its place.
    func testScriptEditorCandidateMakesOneLiteralWriteWithNoFallback() {
        for succeeds in [true, false] {
            let target = scriptEditorTarget()
            target.insertSucceeds = succeeds
            let typing = ImageGuideSemanticTyping(profiles: [.textEdit, Self.scriptEditorCandidate], access: target)
            guard case .bound(let token) = typing.bind(owner: getpid() + 1, window: FakeSemanticTarget.bounds) else {
                return XCTFail()
            }
            XCTAssertEqual(typing.insert(token, valid: { true }), succeeds ? .typed : .unconfirmed)
            XCTAssertEqual(typing.insert(token, valid: { true }), .refused(.stopped))
            XCTAssertEqual(target.inserted, ["Hello from IRIS"])
            XCTAssertEqual(target.contents.string, succeeds ? "-- left Hello from IRIS| right" : "-- left | right")
        }
    }
}
