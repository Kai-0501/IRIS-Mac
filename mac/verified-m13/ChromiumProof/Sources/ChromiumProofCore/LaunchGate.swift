import Foundation

/// The two launches to compare. Everything else about them is identical.
public enum ProbeArm: String, CaseIterable {
    /// No activation. Tests whether plain reads are enough.
    case baseline
    /// Chromium's own accessibility switch, given at launch by a person.
    case forced
}

/// Decides from the browser's launch arguments, before any Accessibility call,
/// that it is running the disposable profile and the synthetic page.
public enum LaunchGate {
    public static let runPrefix = "/private/tmp/iris-m11-chromium."
    static let activation = "--force-renderer-accessibility"

    /// A bundle ID alone does not show which profile is open. `admits` does that.
    /// README.md explains the choice between these.
    public static let bundles: Set<String> = [
        "com.google.chrome.for.testing", "org.chromium.Chromium", "com.google.Chrome"
    ]

    /// Every argument after the executable. Nothing may be missing, extra or repeated.
    static func expected(run: String, arm: ProbeArm) -> [String] {
        var arguments = ["--user-data-dir=\(run)/profile", "--no-first-run", "--no-default-browser-check",
                         "--disable-extensions", "--disable-sync", "--disable-background-networking",
                         "--disable-component-update", "--use-mock-keychain"]
        if arm == .forced { arguments.append(activation) }
        arguments.append("file://\(run)/probe.html")
        return arguments
    }

    public static func admits(_ arguments: [String], run: String, arm: ProbeArm) -> Bool {
        guard run.hasPrefix(runPrefix) else { return false }
        let suffix = run.dropFirst(runPrefix.count)
        guard suffix.utf8.count == 8,
              suffix.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
        else { return false }
        return arguments.dropFirst().sorted() == expected(run: run, arm: arm).sorted()
    }

    /// Decodes KERN_PROCARGS2: a count, the executable path, zero padding, then
    /// that many arguments. The environment follows them and is never decoded.
    public static func arguments(in bytes: [UInt8]) -> [String]? {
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
