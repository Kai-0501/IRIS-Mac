import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import zlib
@testable import ImageGuideCore
@testable import IRIS

/// Fresh, metadata-free 2x1 RGB PNG, constructed entirely in memory.
enum ImageGuideFixture {
    static func png(width: UInt32 = 2, height: UInt32 = 1, format: UInt8 = 2,
                    rows: [UInt8] = [0, 255, 0, 0, 0, 255, 0],
                    extra: String? = nil, suffix: [UInt8] = [],
                    metadata: [(String, [UInt8])] = [], late: String? = nil) -> Data {
        func word(_ value: UInt32) -> [UInt8] {
            withUnsafeBytes(of: value.bigEndian) { Array($0) }
        }
        func chunk(_ name: String, _ payload: [UInt8]) -> [UInt8] {
            let body = Array(name.utf8) + payload
            let crc = body.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
            return word(UInt32(payload.count)) + body + word(UInt32(crc))
        }
        var result: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        result += chunk("IHDR", word(width) + word(height) + [8, format, 0, 0, 0])
        if let extra { result += chunk(extra, [0]) }
        for (kind, payload) in metadata { result += chunk(kind, payload) }
        var length = compressBound(uLong(rows.count))
        var compressed = [UInt8](repeating: 0, count: Int(length))
        let status = compress2(&compressed, &length, rows, uLong(rows.count), Z_BEST_SPEED)
        precondition(status == Z_OK)
        result += chunk("IDAT", Array(compressed.prefix(Int(length))) + suffix)
        if let late { result += chunk(late, [0]) }
        result += chunk("IEND", [])
        return Data(result)
    }
}

final class ImageGuideInputTests: XCTestCase {
    typealias Input = ImageGuideInput

    /// Generated files only, in this test's own disposable folder. The real path
    /// matters: the system temporary path passes through a link, which is refused.
    private func folder() throws -> URL {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("iris-admission-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: made) }
        let real = try XCTUnwrap(realpath(made.path, nil))
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    private func write(_ bytes: Data, _ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: false)
        try bytes.write(to: url)
        return url
    }

    private func refusal(_ url: URL) -> ImageGuideRefusal? {
        guard case .failure(let reason) = Input.read(url, active: { true }) else { return nil }
        return reason
    }

    func testSelectedFileIsReadExactlyWithoutFolderOrAttributeRules() throws {
        let folder = try self.folder()
        let small = ImageGuideFixture.png()
        let url = try write(small, "Screen Shot 2026-12-24 at 1.12.00 PM — 東京.PNG", in: folder)
        XCTAssertEqual(Input.read(url) { true }, .success(small))
        // Ordinary metadata this app has never heard of is not a reason to refuse.
        XCTAssertEqual(setxattr(url.path, "com.example.unrecognized", "x", 1, 0, 0), 0)
        XCTAssertEqual(Input.read(url) { true }, .success(small))
        let large = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })
        XCTAssertEqual(Input.read(try write(large, "large.png", in: folder)) { true }, .success(large))
    }

    func testLinksSpecialFilesSizesAndUnreadableFilesAreRefused() throws {
        let folder = try self.folder()
        let manager = FileManager.default
        let url = try write(ImageGuideFixture.png(), "original.png", in: folder)

        let link = folder.appendingPathComponent("link.png", isDirectory: false)
        try manager.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertEqual(refusal(link), .link)

        let inside = folder.appendingPathComponent("inside", isDirectory: true)
        try manager.createDirectory(at: inside, withIntermediateDirectories: false)
        _ = try write(ImageGuideFixture.png(), "file.png", in: inside)
        let redirected = folder.appendingPathComponent("redirected", isDirectory: true)
        try manager.createSymbolicLink(at: redirected, withDestinationURL: inside)
        XCTAssertNil(refusal(inside.appendingPathComponent("file.png", isDirectory: false)))
        XCTAssertEqual(refusal(redirected.appendingPathComponent("file.png", isDirectory: false)), .link)

        let shared = try write(ImageGuideFixture.png(), "shared.png", in: folder)
        try manager.linkItem(at: shared, to: folder.appendingPathComponent("second.png", isDirectory: false))
        XCTAssertEqual(refusal(shared), .link)

        let directory = folder.appendingPathComponent("directory.png", isDirectory: false)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertEqual(refusal(directory), .kind)
        let pipe = folder.appendingPathComponent("pipe.png", isDirectory: false)
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        XCTAssertEqual(refusal(pipe), .kind)

        XCTAssertEqual(refusal(try write(Data(), "empty.png", in: folder)), .size)
        let oversize = try write(Data([0]), "oversize.png", in: folder)
        XCTAssertEqual(truncate(oversize.path, off_t(Input.encodedLimit + 1)), 0)
        XCTAssertEqual(refusal(oversize), .size)

        XCTAssertEqual(refusal(folder.appendingPathComponent("missing.png", isDirectory: false)), .unreadable)
        if getuid() != 0 {
            XCTAssertEqual(chmod(url.path, 0), 0)
            XCTAssertEqual(refusal(url), .unreadable)
        }
    }

    func testSelectionAndKnownCloudFoldersAreRefusedByNameAlone() throws {
        for raw in ["https://example.invalid/file.png", "file://server/share/file.png", "file:///none/name.jpg",
                    "file:///none/name.png?x", "file:///none/name.png#x", "file:///none/name"] {
            XCTAssertEqual(refusal(try XCTUnwrap(URL(string: raw))), .selection, raw)
        }
        for path in ["/Users/x/Library/CloudStorage/Provider/f.png", "/Users/x/Library/Mobile Documents/a/f.png",
                     "/Users/x/Dropbox/f.png", "/Users/x/OneDrive - Work/f.png", "/Users/x/Google Drive/f.png"] {
            XCTAssertTrue(Input.cloudPath(path), path)
            XCTAssertEqual(refusal(URL(fileURLWithPath: path, isDirectory: false)), .cloud, path)
        }
        for path in ["/Users/x/Pictures/f.png", "/Users/x/Desktop/Dropbox", "/Users/x/Pictures/OneDrive.png"] {
            XCTAssertFalse(Input.cloudPath(path), path)
        }
    }

    func testMetadataFlagsAndFoundationAnswers() {
        func facts(_ change: (inout stat) -> Void = { _ in }) -> Input.Facts {
            var s = stat()
            s.st_mode = S_IFREG | 0o644
            s.st_nlink = 1
            s.st_size = 128
            change(&s)
            return Input.Facts(s)
        }
        XCTAssertNil(facts().refusal)
        XCTAssertNil(facts { $0.st_flags = UInt32(UF_TRACKED) | UInt32(UF_HIDDEN) }.refusal)
        XCTAssertEqual(facts { $0.st_flags = UInt32(SF_DATALESS) }.refusal, .cloud)
        XCTAssertEqual(facts { $0.st_mode = S_IFLNK | 0o644 }.refusal, .link)
        XCTAssertEqual(facts { $0.st_mode = S_IFCHR | 0o644 }.refusal, .kind)
        XCTAssertEqual(facts { $0.st_size = -1 }.refusal, .size)
        XCTAssertNotEqual(facts(), facts { $0.st_ino = 1 })
        XCTAssertNotEqual(facts(), facts { $0.st_mtimespec.tv_nsec = 1 })

        func place(_ local: Bool? = true, _ internalDisk: Bool? = true, alias: Bool? = false, link: Bool? = false,
                   cloud: Bool? = false, item: Bool = false) -> ImageGuideRefusal? {
            Input.place(local: local, internalDisk: internalDisk, alias: alias, symlink: link,
                        ubiquitous: cloud, ubiquitousItem: item)
        }
        XCTAssertNil(place())
        XCTAssertNil(place(cloud: nil))
        XCTAssertNil(place(true, nil))
        XCTAssertEqual(place(true, false), .nonlocal)
        // A negative cloud answer never makes up for a missing local answer.
        for local in [false, nil] as [Bool?] { XCTAssertEqual(place(local), .nonlocal) }
        for bad in [true, nil] as [Bool?] {
            XCTAssertEqual(place(alias: bad), .link)
            XCTAssertEqual(place(link: bad), .link)
        }
        XCTAssertEqual(place(cloud: true), .cloud)
        XCTAssertEqual(place(cloud: nil, item: true), .cloud)
    }

    func testCancellationOrChangeAtEveryCheckpointYieldsNoData() throws {
        let folder = try self.folder()
        let bytes = Data(repeating: 7, count: 200_000)
        var checkpoints = 0
        let steady = try write(bytes, "steady.png", in: folder)
        XCTAssertEqual(Input.read(steady) { checkpoints += 1; return true }, .success(bytes))
        XCTAssertGreaterThan(checkpoints, 5) // before metadata, before open, each chunk, before the last recheck

        for stop in 0..<checkpoints {
            var calls = 0
            let result = Input.read(steady) {
                defer { calls += 1 }
                return calls < stop
            }
            XCTAssertEqual(result, .failure(.stopped), "checkpoint \(stop)")
            XCTAssertEqual(calls, stop + 1)
        }

        let grow: (URL) -> Void = { url in
            let fd = Darwin.open(url.path, O_WRONLY | O_APPEND)
            var byte: UInt8 = 0
            XCTAssertEqual(Darwin.write(fd, &byte, 1), 1)
            Darwin.close(fd)
        }
        let replace: (URL) -> Void = { url in
            let other = url.appendingPathExtension("new")
            do { try bytes.write(to: other) } catch { XCTFail("fixture write failed"); return }
            XCTAssertEqual(Darwin.rename(other.path, url.path), 0)
        }
        // Checkpoint 0 precedes the first metadata read, so there is nothing to compare yet.
        for (name, change) in [("grow", grow), ("replace", replace)] {
            for moment in 1..<checkpoints {
                let url = try write(bytes, name + "\(moment).png", in: folder)
                var calls = 0
                let result = Input.read(url) {
                    if calls == moment { change(url) }
                    calls += 1
                    return true
                }
                XCTAssertEqual(result, .failure(.changed), "\(name) \(moment)")
            }
        }
    }

    func testScopeStopsOnlyIfStartedAndMaterializationPolicyIsRestored() throws {
        struct Failure: Error {}
        for started in [true, false] {
            var stops = 0, runs = 0
            Input.scoped(start: { started }, stop: { stops += 1 }) { runs += 1; XCTAssertEqual(stops, 0) }
            XCTAssertEqual(runs, 1) // a false start is not a refusal
            XCTAssertEqual(stops, started ? 1 : 0)
            XCTAssertThrowsError(try Input.scoped(start: { started }, stop: { stops += 1 }) { throw Failure() })
            XCTAssertEqual(stops, started ? 2 : 0)
        }
        func policy() -> Int32 { getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) }
        let before = policy()
        XCTAssertEqual(try Input.withoutMaterializing { policy() }, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        XCTAssertThrowsError(try Input.withoutMaterializing { throw Failure() })
        XCTAssertEqual(policy(), before)
    }

    @MainActor func testAdmittedFileStillNeedsTheBoundedDecoder() async throws {
        let folder = try self.folder()
        let worker = ImageGuideWorker()
        @MainActor func outcome(_ bytes: Data, _ name: String) async throws -> String {
            let url = try write(bytes, name, in: folder)
            return await withCheckedContinuation { continuation in
                let started = worker.decode(session: UUID(), until: ContinuousClock.now + .seconds(10),
                                            source: { Input.read(url, active: $0) }, finish: { result in
                    switch result {
                    case .success(let raster): continuation.resume(returning: "\(raster.width)x\(raster.height)")
                    case .failure(let reason): continuation.resume(returning: reason.rawValue)
                    }
                })
                if !started { continuation.resume(returning: "busy") }
            }
        }
        let valid = try await outcome(ImageGuideFixture.png(), "valid.png")
        XCTAssertEqual(valid, "2x1")
        for (index, bytes) in [Data("not a png".utf8), Data(ImageGuideFixture.png().dropLast()),
                               ImageGuideFixture.png(height: 8193),
                               ImageGuideFixture.png(width: 4001, height: 3000)].enumerated() {
            let refused = try await outcome(bytes, "invalid\(index).png")
            XCTAssertEqual(refused, "image", "case \(index)")
        }
        let empty = try await outcome(Data(), "empty.png")
        XCTAssertEqual(empty, "size")
    }

    func testRasterAndStrideLimits() {
        typealias Size = ImageGuidePNG.Size
        XCTAssertTrue(Size(width: 4000, height: 3000).fits(stride: 16000))
        XCTAssertFalse(Size(width: 4000, height: 3000).fits(stride: 20000))
        XCTAssertFalse(Size(width: 4000, height: 3000).fits(stride: 11999))
        XCTAssertFalse(Size(width: 4001, height: 3000).allowed)
        XCTAssertFalse(Size(width: 8193, height: 1).allowed)
        XCTAssertFalse(Size(width: 1, height: 8193).allowed)
        XCTAssertFalse(Size(width: 1, height: 1).fits(stride: .max))
        XCTAssertFalse(Size(width: .max, height: .max).allowed)
    }

    func testImageIODestinationRGBAndRGBAWithMetadataNormalizeOntoWhite() throws {
        for alpha in [CGImageAlphaInfo.noneSkipLast, .premultipliedLast] {
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8,
                bytesPerRow: 256, space: space, bitmapInfo: alpha.rawValue))
            context.clear(CGRect(x: 0, y: 0, width: 64, height: 32))
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            let data = try XCTUnwrap(CFDataCreateMutable(nil, 0))
            let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
            let properties = [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary
            CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), properties)
            XCTAssertTrue(CGImageDestinationFinalize(output))
            let encoded = data as Data
            XCTAssertEqual(encoded[25], alpha == .noneSkipLast ? 2 : 6)
            XCTAssertNotNil(encoded.range(of: Data("pHYs".utf8)))
            let image = try XCTUnwrap(ImageGuidePNG.decode(encoded) { true })
            XCTAssertEqual(image.width, 64)
            XCTAssertEqual(image.height, 32)
            XCTAssertEqual(image.alphaInfo, .noneSkipLast)
            XCTAssertEqual(image.colorSpace?.name as String?, CGColorSpace.sRGB as String)
            if alpha == .premultipliedLast {
                let pixels = try XCTUnwrap(image.dataProvider?.data)
                let bytes = try XCTUnwrap(CFDataGetBytePtr(pixels))
                XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes, count: 3)), [0, 0, 0])
                XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes + 48 * 4, count: 3)), [255, 255, 255])
            }
        }
    }

    func testBoundedColorHintsBeforeDataOnly() {
        let hints: [(String, [UInt8])] = [("sRGB", [0]), ("gAMA", [0, 0, 177, 143]),
                                        ("cHRM", Array(repeating: 0, count: 32)), ("sBIT", [8, 8, 8]),
                                        ("pHYs", [0, 0, 11, 19, 0, 0, 11, 19, 1])]
        XCTAssertNotNil(ImageGuidePNG.decode(ImageGuideFixture.png(metadata: hints)) { true })
        XCTAssertNotNil(ImageGuidePNG.decode(ImageGuideFixture.png(format: 6, rows: [0, 1, 2, 3, 0, 5, 6, 7, 128])) { true })
        for data in [ImageGuideFixture.png(late: "sRGB"), ImageGuideFixture.png(metadata: hints + [hints[0]]),
                     ImageGuideFixture.png(metadata: [("sRGB", [5])]), ImageGuideFixture.png(extra: "pHYs"),
                     ImageGuideFixture.png(extra: "iCCP"), ImageGuideFixture.png(extra: "iTXt"),
                     ImageGuideFixture.png(extra: "gAMA"), ImageGuideFixture.png(extra: "fdAT")] {
            XCTAssertNil(ImageGuidePNG.decode(data) { true })
        }
    }

    func testOneCompleteEagerOpaquePNGOnly() throws {
        let valid = ImageGuideFixture.png()
        let raster = try XCTUnwrap(ImageGuidePNG.decode(valid) { true })
        XCTAssertEqual(raster.width, 2)
        XCTAssertEqual(raster.height, 1)
        XCTAssertNil(ImageGuidePNG.decode(valid) { false })
        var corrupt = valid
        corrupt[30] ^= 1
        let rejected = [
            Data(), corrupt, Data(valid.dropLast()), valid + Data([0]), valid + valid,
            Data(count: Input.encodedLimit + 1), ImageGuideFixture.png(format: 6),
            ImageGuideFixture.png(width: 0), ImageGuideFixture.png(width: .max),
            ImageGuideFixture.png(height: 8193), ImageGuideFixture.png(width: 4001, height: 3000),
            ImageGuideFixture.png(rows: [5, 1, 2, 3, 4, 5, 6]), ImageGuideFixture.png(rows: [0, 1, 2]),
            ImageGuideFixture.png(rows: [0, 1, 2, 3, 4, 5, 6, 7]), ImageGuideFixture.png(suffix: [0]),
            ImageGuideFixture.png(extra: "acTL"), ImageGuideFixture.png(extra: "fcTL"),
            ImageGuideFixture.png(extra: "eXIf"), ImageGuideFixture.png(extra: "tRNS")
        ]
        for (index, data) in rejected.enumerated() {
            XCTAssertNil(ImageGuidePNG.decode(data) { true }, "case \(index)")
        }
    }
}
