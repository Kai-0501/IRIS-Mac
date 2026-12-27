import CryptoKit
import Foundation
import ImageGuideCore

/// The one generated image packaged with this app. It goes through the same file
/// admission as IRIS, and only its exact bytes are accepted.
struct SyntheticSmokeFixture {
    static let digest = "e37d13bee2170a3b355f91f9367a843ece0e6a4e6a59bfc7ec3e33ea8fa0800e"
    static let name = "IRISM1SmokeFixture.png"
    static let bundled = Self(location: Bundle.main.resourceURL?.appendingPathComponent(name, isDirectory: false))

    let location: URL?

    static func verified(_ bytes: Data) -> Data? {
        let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return actual == digest ? bytes : nil
    }

    func load(active: () -> Bool) -> Result<Data, ImageGuideRefusal> {
        guard let location else { return .failure(.unreadable) }
        return ImageGuideInput.read(location, active: active).flatMap { bytes -> Result<Data, ImageGuideRefusal> in
            guard let exact = Self.verified(bytes) else { return .failure(.image) }
            return .success(exact)
        }
    }
}
