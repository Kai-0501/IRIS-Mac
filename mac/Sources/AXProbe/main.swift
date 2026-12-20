import AppKit
import ApplicationServices

// Voluntary diagnostic only. Inspect aggregate roles in one frontmost TextEdit window.
// No title, text, selection or value is requested. No input events are generated.
func read(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
    return value
}

guard AXIsProcessTrusted() else {
    print("Accessibility unavailable. No permission prompt issued.")
    exit(2)
}
print("Focus a disposable TextEdit window within four seconds.")
Thread.sleep(forTimeInterval: 4)
guard let app = NSWorkspace.shared.frontmostApplication,
      app.bundleIdentifier == "com.apple.TextEdit" else {
    print("Skipped. TextEdit is not frontmost.")
    exit(3)
}
let root = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(root, 0.15)
guard let raw = read(root, kAXFocusedWindowAttribute as CFString),
      CFGetTypeID(raw) == AXUIElementGetTypeID() else {
    print("No accessible window.")
    exit(4)
}
let window = raw as! AXUIElement
var queue: [AXUIElement] = [window]
var counts = [String: Int]()
var index = 0
let start = ProcessInfo.processInfo.systemUptime
while index < queue.count, index < 128, ProcessInfo.processInfo.systemUptime - start < 1 {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
        print("Focus changed. Discarded.")
        exit(5)
    }
    let node = queue[index]
    index += 1
    guard let role = read(node, kAXRoleAttribute as CFString) as? String else { continue }
    let known = ["AXButton", "AXTextArea", "AXScrollArea", "AXWindow", "AXGroup", "AXToolbar"]
    counts[known.contains(role) ? role : "other", default: 0] += 1
    if role == "AXTextArea" || role == "AXTextField" { continue }
    if let children = read(node, kAXChildrenAttribute as CFString) as? [AXUIElement] {
        queue.append(contentsOf: children.prefix(max(0, 128 - queue.count)))
    }
}
print("Sampled", index, "nodes.", counts)
