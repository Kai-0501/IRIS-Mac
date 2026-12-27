import CoreGraphics
import Foundation
import zlib

/// Pixel dimensions requested for one still snapshot. Large windows are scaled
/// down with their aspect ratio, never up.
package struct ImageGuideSnapshotSize: Equatable {
    /// At three bytes per pixel, even incompressible content of this size stays
    /// under the PNG path's encoded limit.
    static let pixelLimit = 4_000_000
    static let sideLimit = 8192
    package let width, height: Int

    package init?(rect: CGRect, scale: Double) {
        // rect.size keeps a negative extent visible. rect.width would hide it.
        let points = rect.size
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, points.width.isFinite, points.height.isFinite,
              points.width > 0, points.height > 0, scale.isFinite, scale > 0 else { return nil }
        let wide = Double(points.width) * scale, high = Double(points.height) * scale
        guard wide.isFinite, high.isFinite, wide >= 1, high >= 1, (wide * high).isFinite else { return nil }
        let side = Double(Self.sideLimit)
        let factor = min(1, side / wide, side / high, (Double(Self.pixelLimit) / (wide * high)).squareRoot())
        width = Int((wide * factor).rounded(.down))
        height = Int((high * factor).rounded(.down))
        guard Self.allowed(width: width, height: height) else { return nil }
    }

    static func allowed(width: Int, height: Int) -> Bool {
        ImageGuidePNG.Size(width: width, height: height).allowed && width * height <= pixelLimit
    }

    /// The returned image is measured. The request alone proves nothing.
    package func admits(width: Int, height: Int) -> Bool {
        (1...self.width).contains(width) && (1...self.height).contains(height)
    }
}

/// What one picker reply says about itself. Counts, owner and geometry only.
/// Never a window title or any content.
package struct ImageGuideWindowFacts {
    var windowStyle: Bool
    var windows, displays, applications: Int
    var owner: Int32?
    var ownerBundle: String?
    var rect: CGRect
    var scale: Double

    package init(windowStyle: Bool, windows: Int, displays: Int, applications: Int,
                 owner: Int32?, ownerBundle: String?, rect: CGRect, scale: Double) {
        self.windowStyle = windowStyle
        self.windows = windows
        self.displays = displays
        self.applications = applications
        self.owner = owner
        self.ownerBundle = ownerBundle
        self.rect = rect
        self.scale = scale
    }

    /// Exactly one window of another, known process. Anything else is refused.
    package func admitted(ownProcess: Int32, ownBundle: String) -> ImageGuideSnapshotSize? {
        guard windowStyle, windows == 1, displays == 0, applications == 0,
              let owner, owner > 0, owner != ownProcess, ownerBundle != ownBundle else { return nil }
        return ImageGuideSnapshotSize(rect: rect, scale: scale)
    }
}

/// One entry of the system's on-screen window list. Apple documents that list,
/// when asked for on-screen windows only, as ordered from front to back.
/// Number, owner, layer, alpha and bounds only. Never a name or any content.
package struct ImageGuideListedWindow: Equatable {
    package var id: UInt32
    package var owner: Int32
    package var layer: Int
    package var alpha: Double
    package var bounds: CGRect
    package var onScreen: Bool

    package init(id: UInt32, owner: Int32, layer: Int, alpha: Double, bounds: CGRect, onScreen: Bool) {
        self.id = id
        self.owner = owner
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
        self.onScreen = onScreen
    }

    /// Normal layer, drawn, and with a real extent on screen.
    var shown: Bool {
        layer == 0 && onScreen && owner > 0 && alpha.isFinite && alpha > 0
            && bounds.origin.x.isFinite && bounds.origin.y.isFinite
            && bounds.size.width.isFinite && bounds.size.height.isFinite
            && bounds.size.width > 0 && bounds.size.height > 0
    }

    /// Reads only the six keys above. A missing or malformed required value, or
    /// a repeated window number, makes the whole list unusable.
    package static func list(_ entries: [[String: Any]]) -> [ImageGuideListedWindow]? {
        var result: [ImageGuideListedWindow] = []
        var seen = Set<UInt32>()
        for entry in entries {
            guard let number = entry[kCGWindowNumber as String] as? Int, let id = UInt32(exactly: number), id != 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int, let owner = Int32(exactly: pid),
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let alpha = entry[kCGWindowAlpha as String] as? Double,
                  let box = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: box as CFDictionary),
                  seen.insert(id).inserted else { return nil }
            // Optional key. The on-screen-only list holds on-screen windows, so
            // only an explicit false counts against a window.
            let onScreen = entry[kCGWindowIsOnscreen as String].map { ($0 as? Bool) == true } ?? true
            result.append(ImageGuideListedWindow(id: id, owner: owner, layer: layer, alpha: alpha,
                                                 bounds: bounds, onScreen: onScreen))
        }
        return result
    }
}

/// What the capture framework says about one shareable window. Its list has no
/// documented order, so it is used only to confirm the chosen window.
package struct ImageGuideShareableWindow: Equatable {
    package var id: UInt32
    package var owner: Int32?
    package var layer: Int
    package var onScreen: Bool

    package init(id: UInt32, owner: Int32?, layer: Int, onScreen: Bool) {
        self.id = id
        self.owner = owner
        self.layer = layer
        self.onScreen = onScreen
    }
}

/// Picks the foreground process's frontmost normal window, or nothing.
/// Never falls back to a later window, another process, or a display.
package enum ImageGuideActiveWindow {
    package static func choose(owner: Int32, ownProcess: Int32, ordered: [ImageGuideListedWindow]?,
                               shareable: [ImageGuideShareableWindow]) -> UInt32? {
        guard owner > 0, owner != ownProcess, let ordered else { return nil }
        let shown = ordered.filter(\.shown)
        guard let index = shown.firstIndex(where: { $0.owner == owner }) else { return nil }
        let front = shown[index]
        // A normal window of another process (IRIS included) in front of it and
        // overlapping it conflicts with the foreground claim.
        for other in shown[..<index] {
            let overlap = other.bounds.intersection(front.bounds)
            if !overlap.isNull, overlap.width > 0, overlap.height > 0 { return nil }
        }
        // The capture list must describe exactly this window, the same way.
        let matches = shareable.filter { $0.id == front.id }
        guard matches.count == 1, let match = matches.first,
              match.owner == owner, match.layer == 0, match.onScreen else { return nil }
        return front.id
    }
}

/// One picker request at a time for the whole process. The system picker is
/// shared and its replies carry no request identity, so a request abandoned
/// before its reply locks the gate until the app is opened again.
package struct ImageGuideWindowGate {
    private enum Stage: Equatable {
        case idle, asking(UUID), answered(UUID), shooting(UUID), locked
    }
    package enum Answer { case ignored, accepted, foreign }
    private var stage = Stage.idle

    package init() {}

    package var isLocked: Bool { stage == .locked }
    package var isIdle: Bool { stage == .idle }
    package var isShooting: Bool {
        if case .shooting = stage { return true }
        return false
    }

    package mutating func begin(_ request: UUID) -> Bool {
        guard stage == .idle else { return false }
        stage = .asking(request)
        return true
    }

    /// Only the first reply counts. IRIS never has a stream, so a reply about
    /// one belongs to something else and leaves this request unanswered.
    package mutating func answer(_ request: UUID, streamless: Bool) -> Answer {
        guard stage == .asking(request) else { return .ignored }
        stage = streamless ? .answered(request) : .locked
        return streamless ? .accepted : .foreign
    }

    package mutating func shoot(_ request: UUID) -> Bool {
        guard stage == .answered(request) else { return false }
        stage = .shooting(request)
        return true
    }

    /// The reply needed no snapshot, or the snapshot call has returned.
    package mutating func finish(_ request: UUID) {
        if stage == .answered(request) || stage == .shooting(request) { stage = .idle }
    }

    /// True if picker state can be restored now. A snapshot call already in
    /// progress must return first, and it keeps the gate until then.
    package mutating func abandon(_ request: UUID) -> Bool {
        switch stage {
        case .asking(request): stage = .locked
        case .answered(request): stage = .idle
        default: return false
        }
        return true
    }
}

/// Turns one captured image into bytes for the shared strict PNG path. Memory
/// only. The encoder writes three chunk kinds itself because the system encoder
/// may add private chunks that the strict path refuses.
package enum ImageGuideSnapshot {
    package static func encode(_ image: CGImage, active: () -> Bool) -> Result<Data, ImageGuideRefusal> {
        guard active() else { return .failure(.stopped) }
        let width = image.width, height = image.height
        guard ImageGuideSnapshotSize.allowed(width: width, height: height),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return .failure(.image) }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard active() else { return .failure(.stopped) }
        guard let base = context.data else { return .failure(.image) }

        // Each row is filter type 0, then red, green and blue.
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let stride = context.bytesPerRow, rowLength = 1 + width * 3
        var rows = [UInt8](repeating: 0, count: rowLength * height)
        // The context owns the memory behind pixels.
        withExtendedLifetime(context) {
            rows.withUnsafeMutableBufferPointer { output in
                for y in 0..<height {
                    var source = y * stride, target = y * rowLength + 1
                    for _ in 0..<width {
                        output[target] = pixels[source]
                        output[target + 1] = pixels[source + 1]
                        output[target + 2] = pixels[source + 2]
                        source += 4
                        target += 3
                    }
                }
            }
        }
        guard active() else { return .failure(.stopped) }

        var length = compressBound(uLong(rows.count))
        var compressed = [UInt8](repeating: 0, count: Int(length))
        guard compress2(&compressed, &length, rows, uLong(rows.count), Z_BEST_SPEED) == Z_OK else { return .failure(.image) }
        guard active() else { return .failure(.stopped) }
        compressed.removeLast(compressed.count - Int(length))

        var result = Data([137, 80, 78, 71, 13, 10, 26, 10])
        append("IHDR", word(width) + word(height) + [8, 2, 0, 0, 0], to: &result)
        append("IDAT", compressed, to: &result)
        append("IEND", [], to: &result)
        return result.count <= ImageGuidePNG.encodedLimit ? .success(result) : .failure(.size)
    }

    private static func word(_ value: Int) -> [UInt8] {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Array($0) }
    }

    private static func append(_ kind: String, _ payload: [UInt8], to data: inout Data) {
        let body = Array(kind.utf8) + payload
        let checksum = body.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
        data.append(contentsOf: word(payload.count))
        data.append(contentsOf: body)
        data.append(contentsOf: word(Int(checksum)))
    }
}
