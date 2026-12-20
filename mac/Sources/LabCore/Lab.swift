import Foundation

public enum Target: String, CaseIterable, Identifiable {
    case grid = "n1", list = "n2", cards = "n3", send = "n4"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .grid: return "Grid"
        case .list: return "List"
        case .cards: return "Cards"
        case .send: return "Send"
        }
    }
    public static func exact(_ goal: String) -> Target? {
        let parts = goal.lowercased().split(whereSeparator: { $0.isWhitespace })
        guard parts.count == 2, ["show", "highlight", "press", "click", "find", "select"].contains(String(parts[0]))
        else { return nil }
        return allCases.first { $0.label.lowercased() == String(parts[1]) }
    }
}

public struct Lab {
    public init() {}
    public private(set) var grid = false
    public private(set) var layout = Target.list
    public private(set) var highlight: Target?
    public private(set) var pending: Target?
    public private(set) var status = "Try “show Cards” or “click Grid”."
    public private(set) var epoch = 0
    private var deadline = 0.0
    private var act = false
    private var waiting = false

    public mutating func stop(_ message: String = "Stopped") {
        epoch += 1
        highlight = nil
        pending = nil
        waiting = false
        status = message
    }

    public mutating func begin(act: Bool, now: Double) -> Int {
        stop("Finding the control…")
        self.act = act
        waiting = true
        deadline = now + 10
        return epoch
    }

    public mutating func offer(_ target: Target?, ticket: Int, now: Double) {
        guard ticket == epoch, waiting else { return }
        waiting = false
        guard now < deadline else { return stop("Expired") }
        guard let target else { return stop("No unique match. Try a label.") }
        guard !act || target != .send else { return stop("Sending is manual only.") }
        highlight = target
        if act { pending = target }
        status = act ? "Preview · \(target.label)" : "Here’s \(target.label)."
    }

    public mutating func confirm(_ target: Target, ticket: Int, now: Double) {
        guard ticket == epoch else { return }
        guard now < deadline, pending == target, target != .send else { return stop("Expired or changed") }
        stop("Applied in the lab · \(target.label)")
        if target == .grid { grid.toggle() } else { layout = target }
    }
}
