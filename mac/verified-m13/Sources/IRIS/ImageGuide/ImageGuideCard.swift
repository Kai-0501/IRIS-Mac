import AppKit
import SwiftUI

package enum ImageGuideLayout {
    package static let card = CGSize(width: 600, height: 660)
    static let preview = CGSize(width: 556, height: 160)
    static let field = CGSize(width: 240, height: 27)
}

/// Fixed wording for the input step, supplied by the linked target.
package struct ImageGuideCopy {
    /// Wording for one window snapshot. Without it the card has no such control.
    package struct Capture {
        let badge, idleBadge, disclosure, action, choosing: String

        package init(badge: String, idleBadge: String, disclosure: String, action: String, choosing: String) {
            self.badge = badge
            self.idleBadge = idleBadge
            self.disclosure = disclosure
            self.action = action
            self.choosing = choosing
        }
    }

    let badge, introduction, action, idle, choosing, refused: String
    let capture: Capture?
    /// Disclosure shown next to Speak Question. Without it the card has no such control.
    let voice: String?

    package init(badge: String, introduction: String, action: String,
                 idle: String, choosing: String, refused: String, capture: Capture? = nil, voice: String? = nil) {
        self.capture = capture
        self.voice = voice
        self.badge = badge
        self.introduction = introduction
        self.action = action
        self.idle = idle
        self.choosing = choosing
        self.refused = refused
    }
}

@MainActor package struct ImageGuideCard<Accessory: View>: View {
    @State private var host: any ImageGuideHost
    private let copy: ImageGuideCopy
    private let accessory: Accessory

    package init(host: any ImageGuideHost, copy: ImageGuideCopy, @ViewBuilder accessory: () -> Accessory) {
        _host = State(initialValue: host)
        self.copy = copy
        self.accessory = accessory()
    }

    package var body: some View { Content(host: host, copy: copy, accessory: accessory) }

    @MainActor private struct Content: View {
        let host: any ImageGuideHost
        let copy: ImageGuideCopy
        let accessory: Accessory
        @StateObject private var guide: ImageGuideController

        init(host: any ImageGuideHost, copy: ImageGuideCopy, accessory: Accessory) {
            self.host = host
            self.copy = copy
            self.accessory = accessory
            _guide = StateObject(wrappedValue: ImageGuideController(environment: host))
        }

        private var badge: String {
            switch guide.source {
            case .file: return copy.badge
            case .window: return copy.capture?.badge ?? copy.badge
            case nil: return copy.capture?.idleBadge ?? copy.badge
            }
        }

        private var status: String {
            let window = guide.source == .window
            switch guide.phase {
            case .empty: return copy.idle
            case .choosing: return window ? copy.capture?.choosing ?? copy.choosing : copy.choosing
            case .validating: return window ? "Taking one snapshot and checking it locally…" : "Checking the file locally…"
            case .preview: // only a snapshot waits here
                return "Static snapshot, not live. Check the preview, then confirm to read it. It expires after 60 seconds."
            case .reading: return "Reading this image on your Mac… Up to 60 seconds. Clear stops it."
            case .ready: return "Read complete. Ask below. The result expires after 60 seconds."
            case .stopped(let cause):
                switch cause {
                case .foregroundUnsafe: return copy.refused
                case .workerUnavailable: return "IRIS is busy. Nothing was started. Try again shortly."
                case .fileRejected: return guide.refusal?.message ?? "This file could not be checked."
                case .readingFailed: return "IRIS could not read this image reliably."
                case .timedOut: return "Time expired. The image and result were cleared."
                case .cancelled: return "Selection cancelled."
                case .windowRefused: return "That choice was not one supported window of another app. No snapshot was taken."
                case .captureFailed: return "There is no new snapshot. macOS may have denied access. If you just allowed it, quit and reopen IRIS."
                case .captureLocked: return "Capture Window is off because its last picker did not finish. Quit and reopen IRIS to use it again."
                }
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Ask About an Image").font(.title2.bold())
                    Text(verbatim: badge).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    // Escape belongs to the system picker while one is open.
                    Button("Clear") { guide.clear() }
                        .keyboardShortcut(guide.source == .window && guide.phase == .choosing
                                            ? nil : KeyboardShortcut.cancelAction)
                }
                Text(verbatim: copy.introduction)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let capture = copy.capture {
                    Text(verbatim: capture.disclosure)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(copy.action) { guide.choose() }.disabled(!guide.canChoose)
                    if let capture = copy.capture {
                        Button(capture.action) { guide.choose(.window) }.disabled(!guide.canChoose)
                    }
                    // A chosen file is read at once. Only a snapshot waits for this.
                    if guide.source == .window, let ticket = guide.ticket {
                        Button("Confirm & Read Locally") { guide.confirm(ticket) }
                            .buttonStyle(.borderedProminent).disabled(guide.phase != .preview)
                    }
                }
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                    if let image = guide.image {
                        Image(decorative: image, scale: 1, orientation: .up)
                            .resizable().scaledToFit().padding(6)
                    } else if guide.phase == .validating {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Preview", systemImage: "photo").foregroundStyle(.secondary)
                    }
                }.frame(minWidth: ImageGuideLayout.preview.width, maxWidth: .infinity,
                        minHeight: ImageGuideLayout.preview.height, maxHeight: .infinity)
                Text(verbatim: status).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                accessory
                if guide.phase == .ready, let ticket = guide.ticket { question(ticket) }
                Text("Reading can miss or misread text. Only a unique, confident whole line can match. No match does not mean the text is absent.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(22)
            .background(ImageGuideWindowLink(host: host, guide: guide).frame(width: 1, height: 1))
            .task(id: guide.hasSession) {
                while guide.hasSession {
                    do { try await Task.sleep(for: .milliseconds(250), clock: .continuous) }
                    catch { return }
                    guide.check()
                }
            }
            .onDisappear { guide.clear() }
        }

        @ViewBuilder private func question(_ ticket: ImageGuideController.Ticket) -> some View {
            HStack {
                Text("Question")
                ImageGuideField(guide: guide, ticket: ticket)
                    .id(ticket.preview)
                    .frame(width: ImageGuideLayout.field.width, height: ImageGuideLayout.field.height)
                    .background(.background, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.4)))
                Button("Reset") { guide.resetQuery(ticket) }
                Button("Ask IRIS") { guide.ask(ticket) }
                    .buttonStyle(.borderedProminent)
                    .disabled(guide.invalidEdit || guide.grounding == .asking || guide.hearing.isActive)
            }
            if let disclosure = copy.voice { voice(ticket, disclosure) }
            // At most one of these two results exists at a time.
            switch guide.grounding {
            case .asking:
                Text("Asking the on-device model which line is relevant…").foregroundStyle(.secondary)
            case .settled(.match(let text)):
                Text(verbatim: "Evidence IRIS read: “" + text + "”. Quoted only. It may not answer your question.")
                    .fontWeight(.medium).textSelection(.disabled).fixedSize(horizontal: false, vertical: true)
            case .settled(.abstain):
                Text("ABSTAIN · Unsupported question or no single confident line that fits it.")
            case .unavailable:
                Text("ABSTAIN · The on-device model is unavailable, busy or did not finish.")
            case nil:
                EmptyView()
            }
            if guide.grounding == nil { found }
        }

        /// One button that starts and stops, so it works the same from the keyboard.
        @ViewBuilder private func voice(_ ticket: ImageGuideController.Ticket, _ disclosure: String) -> some View {
            let on = guide.hearing.microphoneRequested
            HStack {
                Button {
                    if on { guide.finishListening(ticket) } else { guide.listen(ticket) }
                } label: {
                    Label(on ? "Stop Recording" : "Speak Question", systemImage: on ? "stop.circle.fill" : "mic")
                }
                .tint(on ? Color.red : nil).disabled(guide.hearing == .transcribing)
                Text(verbatim: hearing).fontWeight(on ? .semibold : .regular)
                    .foregroundStyle(on ? Color.red : Color.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: disclosure)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }

        private var hearing: String {
            switch guide.hearing {
            case .idle: return "Microphone is off. Your words appear in the field. Check them, then click Ask IRIS."
            case .starting: return "Starting the microphone…"
            case .recording: return "RECORDING · Stops after \(ImageGuideController.recordingLimit) seconds at most."
            case .transcribing: return "Microphone is off. Turning speech into text on your Mac…"
            case .refused(.asked): return "Nothing was recorded. If you allow access in macOS, click Speak Question again."
            case .refused(.denied): return "Nothing was recorded. macOS denies IRIS the Microphone or Speech Recognition."
            case .refused(.unavailable): return "Nothing was recorded. On-device speech recognition or a microphone is unavailable."
            case .refused(.nothing): return "Microphone is off. No words were recognized. Try again or type."
            }
        }

        @ViewBuilder private var found: some View {
            switch guide.answer {
            case .match(let text):
                Text(verbatim: "OCR read one matching line: “" + text + "”").fontWeight(.medium)
                    .textSelection(.disabled).fixedSize(horizontal: false, vertical: true)
            case .abstain:
                Text("ABSTAIN · Invalid or long input. Reset to edit.")
            case nil:
                Text("Type one short question, or one line exactly as shown.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// An ordinary editable text view with its own storage, no shared field editor,
/// undo history, services, clipboard, drag destinations or automatic links.
@MainActor private struct ImageGuideField: NSViewRepresentable {
    @ObservedObject var guide: ImageGuideController
    let ticket: ImageGuideController.Ticket

    func makeNSView(context: Context) -> NSScrollView {
        let frame = NSRect(origin: .zero, size: ImageGuideLayout.field)
        let scroll = NSScrollView(frame: frame)
        scroll.drawsBackground = false
        let view = Editor(frame: frame)
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: 10_000, height: 27)
        view.isRichText = false
        view.allowsUndo = false
        view.importsGraphics = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        if #available(macOS 15.0, *) { view.writingToolsBehavior = .none }
        view.drawsBackground = false
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.textContainerInset = NSSize(width: 2, height: 5)
        view.textContainer?.maximumNumberOfLines = 1
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: 10_000, height: 30)
        view.unregisterDraggedTypes()
        view.setAccessibilityLabel("Question for IRIS")
        view.change = { [weak guide] value in guide?.edit(value, for: ticket) }
        view.submit = { [weak guide] in guide?.ask(ticket) }
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? Editor else { return }
        if view.isEditable == guide.invalidEdit { view.isEditable = !guide.invalidEdit }
        view.unregisterDraggedTypes()
        if view.string != guide.query { view.string = guide.query }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Void) {
        guard let view = scroll.documentView as? Editor else { return }
        view.change = nil
        view.submit = nil
        view.string = ""
    }

    final class Editor: NSTextView {
        var change: ((String) -> Void)?
        var submit: (() -> Void)?
        override func didChangeText() { super.didChangeText(); change?(string) }
        /// Return asks once. A held key must not ask again.
        override func insertNewline(_ sender: Any?) {
            if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
            submit?()
        }
        override func copy(_ sender: Any?) {}
        override func cut(_ sender: Any?) {}
        override func paste(_ sender: Any?) {}
        override func pasteAsPlainText(_ sender: Any?) {}
        override func pasteAsRichText(_ sender: Any?) {}
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
        override func menu(for event: NSEvent) -> NSMenu? { nil }
        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                     returnType: NSPasteboard.PasteboardType?) -> Any? { nil }
        override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }
        override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }
    }
}

@MainActor private struct ImageGuideWindowLink: NSViewRepresentable {
    let host: any ImageGuideHost
    let guide: ImageGuideController
    func makeNSView(context: Context) -> Link { Link(host, guide) }
    func updateNSView(_ view: Link, context: Context) {}

    final class Link: NSView {
        private weak var host: (any ImageGuideHost)?
        private weak var guide: ImageGuideController?

        init(_ host: any ImageGuideHost, _ guide: ImageGuideController) {
            self.host = host
            self.guide = guide
            super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
            let center = NotificationCenter.default
            for name in [NSApplication.willHideNotification, NSApplication.willTerminateNotification] {
                center.addObserver(self, selector: #selector(stop), name: name, object: nil)
            }
            for name in host.revocations {
                center.addObserver(self, selector: #selector(leaving), name: name, object: nil)
            }
            for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
                center.addObserver(self, selector: #selector(closing), name: name, object: nil)
            }
            for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                         NSWorkspace.sessionDidResignActiveNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(stop), name: name, object: nil)
            }
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(leaving),
                name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(stop),
                name: Notification.Name("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
        }

        required init?(coder: NSCoder) { return nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let previous = host?.window, previous !== window { guide?.clear() }
            host?.window = window
        }

        @objc private func closing(_ note: Notification) {
            guard let closing = note.object as? NSWindow, closing === window else { return }
            guide?.clear()
        }

        /// The chosen window may be on another Space, behind the system picker.
        @objc private func leaving(_ note: Notification) {
            if host?.expectsHandoff != true { stop(note) }
        }

        @objc private func stop(_ note: Notification) {
            if guide?.hasSession == true { guide?.clear(.foregroundUnsafe) }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            DistributedNotificationCenter.default().removeObserver(self)
        }
    }
}
