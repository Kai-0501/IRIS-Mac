import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

package enum ImageGuidePNG {
    package static let encodedLimit = 12 * 1024 * 1024

    struct Size: Equatable {
        let width, height: Int
        var allowed: Bool {
            (1...8192).contains(width) && (1...8192).contains(height) && width * height <= 12_000_000
        }
        func fits(stride: Int) -> Bool {
            allowed && stride >= width * 3 && stride <= 8192 * 4 && stride * height <= 48 * 1024 * 1024
        }
    }

    static func decode(_ data: Data, active: () -> Bool) -> CGImage? {
        guard active(), data.count <= encodedLimit,
              let (size, pixels) = profile(data, active: active), active(),
              let source = CGImageSourceCreateWithData(pixels as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              info[kCGImagePropertyPixelWidth] as? Int == size.width,
              info[kCGImagePropertyPixelHeight] as? Int == size.height,
              info[kCGImagePropertyOrientation] == nil || info[kCGImagePropertyOrientation] as? Int == 1,
              active() else { return nil }

        let options = [kCGImageSourceShouldCache: true, kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceShouldAllowFloat: false] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              CGImageSourceGetStatus(source) == .statusComplete, active(),
              image.width == size.width, image.height == size.height, size.fits(stride: image.bytesPerRow),
              image.bitsPerComponent == 8, [24, 32].contains(image.bitsPerPixel),
              image.bytesPerRow >= image.width * (image.bitsPerPixel / 8),
              image.colorSpace?.model == .rgb, !image.isMask,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                      bytesPerRow: size.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard active(), let raster = context.makeImage(), size.fits(stride: raster.bytesPerRow),
              raster.alphaInfo == .noneSkipLast else { return nil }
        return raster
    }

    // Only the original IHDR, contiguous IDATs and IEND reach ImageIO. Drop
    // bounded color and resolution hints without interpreting ICC profiles.
    private static func profile(_ data: Data, active: () -> Bool) -> (Size, Data)? {
        guard data.count >= 57 else { return nil }
        let bytes = [UInt8](data)
        guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        func word(_ index: Int) -> Int {
            bytes[index..<(index + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        var offset = 8
        var size: Size?
        var channels = 0
        var seen = Set<String>()
        var compressed = [UInt8]()
        var pixels = Data(bytes.prefix(8))
        for _ in 0..<4096 {
            guard active(), offset <= bytes.count - 12 else { return nil }
            let length = word(offset)
            guard length <= bytes.count - offset - 12 else { return nil }
            let start = offset + 8, end = start + length
            let checksum = bytes.withUnsafeBufferPointer {
                crc32(0, $0.baseAddress?.advanced(by: offset + 4), uInt(length + 4))
            }
            guard Int(checksum) == word(end),
                  let kind = String(bytes: bytes[(offset + 4)..<start], encoding: .ascii) else { return nil }
            switch kind {
            case "IHDR":
                guard offset == 8, length == 13, bytes[start + 8] == 8,
                      [2, 6].contains(bytes[start + 9]),
                      bytes[(start + 10)..<end].elementsEqual([0, 0, 0]) else { return nil }
                channels = bytes[start + 9] == 6 ? 4 : 3
                let dimensions = Size(width: word(start), height: word(start + 4))
                guard dimensions.allowed else { return nil }
                size = dimensions
            case "IDAT":
                guard size != nil, length > 0 else { return nil }
                compressed.append(contentsOf: bytes[start..<end])
            case "IEND":
                guard let size, length == 0, end + 4 == bytes.count, !compressed.isEmpty,
                      validStream(&compressed, size: size, channels: channels, active: active) else { return nil }
                pixels.append(contentsOf: bytes[offset..<(end + 4)])
                return (size, pixels)
            default:
                guard size != nil, compressed.isEmpty, seen.insert(kind).inserted else { return nil }
                switch kind {
                case "gAMA": guard length == 4, word(start) > 0 else { return nil }
                case "cHRM": guard length == 32 else { return nil }
                case "pHYs": guard length == 9, bytes[start + 8] <= 1 else { return nil }
                case "eXIf":
                    // Ordinary ImageIO PNGs can carry TIFF metadata. Check the
                    // bounded header, then discard the chunk without parsing it.
                    guard (8...65536).contains(length) else { return nil }
                    let header = Array(bytes[start..<(start + 4)])
                    guard header == [73, 73, 42, 0] || header == [77, 77, 0, 42] else { return nil }
                    let field = bytes[(start + 4)..<(start + 8)]
                    let ifd = header[0] == 73
                        ? field.reversed().reduce(0) { ($0 << 8) | Int($1) }
                        : field.reduce(0) { ($0 << 8) | Int($1) }
                    guard ifd >= 8, ifd <= length - 2 else { return nil }
                case "sBIT":
                    guard length == channels, bytes[start..<end].allSatisfy({ (1...8).contains($0) }) else { return nil }
                case "sRGB": guard length == 1, bytes[start] <= 3, !seen.contains("iCCP") else { return nil }
                case "iCCP":
                    guard length <= 512 * 1024, !seen.contains("sRGB"),
                          let separator = bytes[start..<end].firstIndex(of: 0),
                          (1...79).contains(separator - start), end - separator >= 10,
                          bytes[separator + 1] == 0, bytes[separator + 2] & 15 == 8,
                          bytes[separator + 2] >> 4 <= 7, bytes[separator + 3] & 32 == 0,
                          (Int(bytes[separator + 2]) * 256 + Int(bytes[separator + 3])) % 31 == 0 else { return nil }
                default: return nil // includes animation, orientation and arbitrary text
                }
                offset = end + 4
                continue
            }
            pixels.append(contentsOf: bytes[offset..<(end + 4)])
            offset = end + 4
        }
        return nil
    }

    // Reject short, overlong or concatenated zlib streams before eager decode.
    // Only the row filter byte is inspected. ImageIO decodes the pixels.
    private static func validStream(_ bytes: inout [UInt8], size: Size, channels: Int, active: () -> Bool) -> Bool {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return false }
        defer { inflateEnd(&stream) }
        var row = [UInt8](repeating: 0, count: 1 + size.width * channels)
        return bytes.withUnsafeMutableBufferPointer { input in
            stream.next_in = input.baseAddress
            stream.avail_in = uInt(input.count)
            return row.withUnsafeMutableBufferPointer { output in
                for index in 0...size.height {
                    guard active() else { return false }
                    stream.next_out = output.baseAddress
                    stream.avail_out = uInt(output.count)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    if index == size.height {
                        return status == Z_STREAM_END && stream.avail_out == output.count && stream.avail_in == 0
                    }
                    guard stream.avail_out == 0, output[0] <= 4 else { return false }
                    if status == Z_STREAM_END { return index + 1 == size.height && stream.avail_in == 0 }
                    guard status == Z_OK else { return false }
                }
                return false
            }
        }
    }
}
