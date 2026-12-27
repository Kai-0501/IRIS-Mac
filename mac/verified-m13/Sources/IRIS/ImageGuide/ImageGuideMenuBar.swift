import AppKit
import ImageGuideCore
import SwiftUI
import os

/// Brings the one IRIS window forward. It knows only the window that hosts the
/// card and SwiftUI's own action for reopening that scene. It never looks for
/// other windows and never touches the card, its session or its content.
@MainActor final class ImageGuideDoor {
    enum Outcome: String { case raised, restored, opened, unlinked }

    weak var window: NSWindow?
    /// Set by the scene. Its `Window` is unique, so this can never make a second one.
    var open: (() -> Void)?

    var isShowing: Bool { window?.isVisible == true }
    private var front: NSWindow? { window?.attachedSheet ?? window }
    var isFocused: Bool { front?.isKeyWindow == true }

    @discardableResult func present() -> Outcome {
        if let window, window.isMiniaturized || window.isVisible {
            let minimized = window.isMiniaturized
            if minimized { window.deminiaturize(nil) }
            // The ordinary request cannot pass another app's key window until IRIS
            // is active, and macOS may refuse that. This one does not depend on it.
            window.orderFrontRegardless()
            // An attached sheet keeps the keyboard. Its parent must not take it.
            if !isFocused { front?.makeKey() }
            return minimized ? .restored : .raised
        }
        guard let open else { return .unlinked }
        open()
        return .opened
    }
}

/// Install the action as the scene is built. Waiting for a view to appear
/// would leave the first manual open on a windowless launch unlinked.
@MainActor private struct ManualGuide<Content: Scene>: Scene {
    let content: Content
    let door: ImageGuideDoor
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        connect()
        // SceneBuilder supports availability checks without an else branch.
        // Use its availability wrapper to supply exactly one scene on both
        // systems, retaining the ordinary manual guide on macOS 14.
        var scene = SceneBuilder.buildLimitedAvailability(content)
        if #available(macOS 15, *) {
            scene = SceneBuilder.buildLimitedAvailability(
                content.defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled))
        }
        return SceneBuilder.buildOptional(scene)
    }

    private func connect() {
        let openWindow = self.openWindow
        door.open = { openWindow(id: "image-guide") }
    }
}

extension Scene {
    @MainActor func manualGuide(door: ImageGuideDoor) -> some Scene {
        ManualGuide(content: self, door: door)
    }
}

/// The status menu opens the manual guide. Only a physical hold invokes the pill.
@MainActor final class ImageGuideMenuBar: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let trace = Logger(subsystem: "IRIS", category: "menu-bar")
    let door = ImageGuideDoor()
    let background: ImageGuideBackground
    let globe: ImageGuideGlobe
    /// Temporary one-shot TextEdit test. Off at launch, memory only.
    let typeTest: ImageGuideTypeTest
    // Released items disappear from the menu bar.
    private var item: NSStatusItem?
    private let pill = ImageGuidePill()

    override init() {
        let globe = ImageGuideGlobe()
        self.globe = globe
        background = ImageGuideBackground(globe: globe, defaults: .standard,
                                          read: ImageGuideBackground.Access.current)
        typeTest = ImageGuideTypeTest(globeOn: { [weak globe] in globe?.status == .on })
        super.init()
        background.cancelSession = { [weak self] in
            self?.typeTest.cancel()
            self?.pill.dismiss()
        }
        background.changed = { [weak self] in self?.updateStatus() }
        globe.show = { [weak self] in
            Self.trace.notice("event=hold-received")
            self?.summon()
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A packaged agent already has this policy via LSUIElement.
        let app = NSApplication.shared
        if app.activationPolicy() != .accessory { app.setActivationPolicy(.accessory) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        background.terminate()
        workspace.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.item = item
        guard let button = item.button else {
            Self.trace.error("event=item-created button=false")
            return
        }
        let symbol = NSImage(systemSymbolName: "photo", accessibilityDescription: "IRIS")
        symbol?.isTemplate = true
        button.image = symbol
        if symbol == nil {
            item.length = NSStatusItem.variableLength
            button.title = "IRIS"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        observeInterruptions()
        background.start()
        Self.trace.notice("event=item-created button=true")
    }

    private func updateStatus() {
        let label = background.state.notice.map { "IRIS · " + $0 } ?? "IRIS"
        item?.button?.toolTip = label
        item?.button?.setAccessibilityLabel(label)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        background.refresh()
        menu.removeAllItems()
        if let notice = background.state.notice {
            menu.addItem(withTitle: notice, action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(withTitle: "Open IRIS Settings & Guide…", action: #selector(clicked), keyEquivalent: "").target = self
        let title = background.enabled ? "Pause Globe Hold" : "Resume Globe Hold"
        menu.addItem(withTitle: title, action: #selector(toggleHold), keyEquivalent: "").target = self
        if background.enabled, background.state.notice != nil {
            menu.addItem(withTitle: "Check Again", action: #selector(recheck), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit IRIS", action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q").target = NSApplication.shared
    }

    @objc private func toggleHold() { background.setEnabled(!background.enabled) }
    @objc private func recheck() { background.refresh(retryStopped: true) }

    private lazy var workspace = NSWorkspace.shared.notificationCenter
    private static let interruptions: [(Notification.Name, Notification.Name, ImageGuideBackground.Interruption)] = [
        (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .computer),
        (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .display),
        (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, .session),
        (Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked"), .lock)
    ]

    private func observeInterruptions() {
        for (begin, end, reason) in Self.interruptions {
            for name in [begin, end] {
                if reason == .lock {
                    DistributedNotificationCenter.default().addObserver(self, selector: #selector(interrupted(_:)),
                        name: name, object: nil, suspensionBehavior: .deliverImmediately)
                } else {
                    workspace.addObserver(self, selector: #selector(interrupted(_:)), name: name, object: nil)
                }
            }
        }
    }

    @objc private func interrupted(_ notification: Notification) {
        for (begin, end, reason) in Self.interruptions {
            if notification.name == begin { background.suspend(reason) }
            if notification.name == end { background.resume(reason) }
        }
    }

    /// A single `Window` scene would otherwise quit IRIS with its window, and
    /// then nothing would be left to click.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A deliberate Finder reopen can still reach the same window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        pill.dismiss()
        if !door.isShowing { door.present() }
        return true
    }

    /// A permission removed in the meantime must not leave the window saying On.
    func applicationDidBecomeActive(_ notification: Notification) { background.refresh() }

    @objc private func clicked() {
        Self.trace.notice("event=click-received")
        pill.dismiss()
        openFullWindow()
    }

    private func summon() {
        // The physical Fn hold is the only automatic session invocation. It always
        // uses up a test arm first, whatever the target or outcome, even a dismissal.
        let typeTest = self.typeTest.consume()
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let shown = pill.toggle(owner: before, typeTest: typeTest,
                                allowed: { [weak self] in self?.globe.check() == true })
        let same = before == NSWorkspace.shared.frontmostApplication?.processIdentifier
        Self.trace.notice("event=pill-toggle visible=\(shown, privacy: .public) same-foreground=\(same, privacy: .public)")
    }

    private func openFullWindow() {
        let app = NSApplication.shared
        if app.isHidden { app.unhide(nil) }
        app.activate()
        _ = door.present()
    }

}

/// Tells the door which window hosts the scene.
@MainActor struct ImageGuideDoorLink: NSViewRepresentable {
    let door: ImageGuideDoor
    func makeNSView(context: Context) -> Link { Link(door) }

    func updateNSView(_ view: Link, context: Context) {}

    final class Link: NSView {
        private let door: ImageGuideDoor

        init(_ door: ImageGuideDoor) {
            self.door = door
            super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        }

        required init?(coder: NSCoder) { return nil }

        /// Leaving a window changes nothing, because a late departure from an old
        /// window must not undo the link to the new one.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { door.window = window }
        }
    }
}


/// A compact, nonactivating surface. It owns the one explicit Fn session.
@MainActor final class ImageGuidePillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor final class ImageGuidePill: NSObject {
    static let size = NSSize(width: 180, height: 38)
    static let answerSize = NSSize(width: 360, height: 82)
    private var panel: ImageGuidePillPanel?
    private var label: NSTextField?
    private var dot: NSView?
    private var screen: NSScreen?
    private let session = ImageGuidePillSession()

    static func frame(visible: NSRect, screen: NSRect, safeTop: CGFloat,
                      size: NSSize = NSSize(width: 180, height: 38)) -> NSRect {
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        let top = min(visible.maxY, screen.maxY - max(0, safeTop))
        return NSRect(x: visible.midX - width / 2,
                      y: max(visible.minY, top - height - 6), width: width, height: height)
    }

    @discardableResult func toggle(owner: Int32?, typeTest: Bool = false, allowed: @escaping () -> Bool) -> Bool {
        if panel?.isVisible == true { dismiss(); return false }
        let cursor = NSEvent.mouseLocation
        guard let owner, allowed(),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main,
              ImageGuideDisplay.consoleUsable(on: screen) else { return false }
        let frame = Self.frame(visible: screen.visibleFrame, screen: screen.frame,
                               safeTop: screen.safeAreaInsets.top)
        guard frame.width >= Self.size.width, frame.height >= Self.size.height else { return false }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        self.screen = screen
        panel.setFrame(frame, display: false)
        show(.reading)
        panel.orderFrontRegardless()
        guard panel.isVisible else { dismiss(); return false }
        session.start(owner: owner, typeTest: typeTest, validSurface: { [weak self, weak panel] in
            guard let self, let panel, let screen = self.screen else { return false }
            return allowed() && ImageGuideDisplay.consoleUsable(on: screen)
                && panel.isVisible && panel.isOnActiveSpace
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == owner
        }, update: { [weak self] stage in self?.show(stage) },
           close: { [weak self] in self?.dismiss() })
        return panel.isVisible
    }

    @objc func dismiss() {
        session.cancel()
        label?.stringValue = ""
        screen = nil
        panel?.orderOut(nil)
    }

    @objc private func environmentChanged(_ notification: Notification) { dismiss() }

    private func show(_ stage: ImageGuidePillSession.Stage) {
        guard let panel, let label, let screen else { return }
        label.stringValue = stage.text
        label.maximumNumberOfLines = stage.expanded ? 3 : 1
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: stage.expanded ? 13 : 14, weight: .medium)
        let color: NSColor
        switch stage {
        case .listening: color = .systemGreen
        case .answer: color = .systemTeal
        case .message: color = .systemOrange
        default: color = .systemCyan
        }
        dot?.layer?.backgroundColor = color.cgColor
        let size = stage.expanded ? Self.answerSize : Self.size
        panel.setFrame(Self.frame(visible: screen.visibleFrame, screen: screen.frame,
                                 safeTop: screen.safeAreaInsets.top, size: size), display: true)
        panel.contentView?.layer?.cornerRadius = stage.expanded ? 20 : size.height / 2
    }

    private func makePanel() -> ImageGuidePillPanel {
        let panel = ImageGuidePillPanel(contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.setAccessibilityLabel("IRIS assistant")

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.size))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = Self.size.height / 2
        background.layer?.masksToBounds = true
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor.systemCyan.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        self.dot = dot
        let label = NSTextField(wrappingLabelWithString: "")
        label.alignment = .center
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        self.label = label
        background.addSubview(dot)
        background.addSubview(label)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 15),
            dot.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: background.centerYAnchor)
        ])
        panel.contentView = background

        let workspace = NSWorkspace.shared.notificationCenter
        // Sleep and lock also invalidate pending holds and are handled by the delegate.
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(environmentChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        return panel
    }
}
