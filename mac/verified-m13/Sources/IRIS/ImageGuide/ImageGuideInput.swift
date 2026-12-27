import Darwin
import Foundation

/// Why one selected file was refused. Fixed categories only. Never a path, name,
/// system error or file content.
package enum ImageGuideRefusal: String, Error, CaseIterable {
    case selection, cloud, link, nonlocal, kind, size, changed, unreadable, image, stopped

    var message: String {
        switch self {
        case .selection: return "Choose one PNG file."
        case .cloud: return "This looks like a cloud item. Use a local PNG that is not synced."
        case .link: return "Aliases and links are not accepted. Choose the original file."
        case .nonlocal: return "This file is not confirmed to be on a local internal disk."
        case .kind: return "This is not a regular file."
        case .size: return "The file is empty or larger than 12 MiB."
        case .changed: return "The file changed while it was checked."
        case .unreadable: return "macOS did not allow this file to be read."
        case .image: return "Unsupported or damaged PNG."
        case .stopped: return "The check was stopped."
        }
    }
}

/// Reads the one file the caller was handed. It uses that URL as given and opens
/// that file only: no parent directory, no search, no resolved or rebuilt path.
/// The sandbox grant is proven by the read itself, never assumed.
package enum ImageGuideInput {
    static let encodedLimit = ImageGuidePNG.encodedLimit

    /// Call only with the URL just returned by the adapter's own selection.
    package static func read(_ url: URL, active: () -> Bool) -> Result<Data, ImageGuideRefusal> {
        do {
            return .success(try scoped(start: url.startAccessingSecurityScopedResource,
                                       stop: url.stopAccessingSecurityScopedResource) {
                try withoutMaterializing { try admit(url, active: active) }
            })
        } catch let refusal as ImageGuideRefusal {
            return .failure(refusal)
        } catch { return .failure(.unreadable) }
    }

    /// A false start only means there is no scope to end. It neither grants nor refuses.
    static func scoped<T>(start: () -> Bool, stop: () -> Void, _ body: () throws -> T) rethrows -> T {
        let started = start()
        defer { if started { stop() } }
        return try body()
    }

    /// Asks the kernel to fail, not download, if this thread meets a dataless item.
    /// This does not govern the panel, a file provider or any other process.
    static func withoutMaterializing<T>(_ body: () throws -> T) throws -> T {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(type, IOPOL_SCOPE_THREAD)
        guard previous >= 0,
              setiopolicy_np(type, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0
        else { throw ImageGuideRefusal.unreadable }
        defer { _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, previous) }
        return try body()
    }

    struct Facts: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let links: nlink_t
        let flags: UInt32
        let size: Int64
        let times: [Int]

        init(_ s: stat) {
            device = s.st_dev
            inode = s.st_ino
            mode = s.st_mode
            links = s.st_nlink
            flags = s.st_flags
            size = s.st_size
            times = [s.st_mtimespec.tv_sec, s.st_mtimespec.tv_nsec, s.st_ctimespec.tv_sec, s.st_ctimespec.tv_nsec]
        }

        var refusal: ImageGuideRefusal? {
            if mode & S_IFMT == S_IFLNK { return .link }
            if mode & S_IFMT != S_IFREG { return .kind }
            if flags & UInt32(SF_DATALESS) != 0 { return .cloud }
            if links != 1 { return .link }
            return (1...Int64(encodedLimit)).contains(size) ? nil : .size
        }
    }

    /// Best effort by folder name, without opening any folder. A miss proves nothing.
    static func cloudPath(_ path: String) -> Bool {
        path.lowercased().split(separator: "/").dropLast().contains {
            ["mobile documents", "cloudstorage", "file provider storage", "icloud drive",
             "dropbox", "google drive", "googledrive"].contains(String($0))
                || $0.hasPrefix("onedrive") || $0.hasPrefix("com~apple~")
        }
    }

    /// Any positive cloud answer refuses. A false or missing one is not proof of locality.
    /// Local, alias and link answers must be explicit. The internal answer can be
    /// unavailable, so only an explicit external answer refuses.
    static func place(local: Bool?, internalDisk: Bool?, alias: Bool?, symlink: Bool?,
                      ubiquitous: Bool?, ubiquitousItem: Bool) -> ImageGuideRefusal? {
        if ubiquitous == true || ubiquitousItem { return .cloud }
        if alias != false || symlink != false { return .link }
        return local == true && internalDisk != false ? nil : .nonlocal
    }

    private static func failure(_ code: Int32) -> ImageGuideRefusal {
        switch code {
        case EDEADLK: return .cloud // dataless item, not materialized
        case ELOOP: return .link
        default: return .unreadable
        }
    }

    private static func named(_ url: URL) throws -> Facts {
        var s = stat()
        let code: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return EINVAL }
            return lstat(path, &s) == 0 ? 0 : errno
        }
        guard code == 0 else { throw failure(code) }
        return Facts(s)
    }

    private static func opened(_ fd: Int32) throws -> Facts {
        var s = stat()
        guard fstat(fd, &s) == 0 else { throw ImageGuideRefusal.unreadable }
        return Facts(s)
    }

    private static func place(_ url: URL) throws -> ImageGuideRefusal? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: [
            .volumeIsLocalKey, .volumeIsInternalKey, .isAliasFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey
        ]) else { throw ImageGuideRefusal.unreadable }
        return place(local: values.volumeIsLocal, internalDisk: values.volumeIsInternal,
                     alias: values.isAliasFile, symlink: values.isSymbolicLink,
                     ubiquitous: values.isUbiquitousItem,
                     ubiquitousItem: FileManager.default.isUbiquitousItem(at: fresh))
    }

    private static func admit(_ url: URL, active: () -> Bool) throws -> Data {
        func proceed() throws { guard active() else { throw ImageGuideRefusal.stopped } }

        try proceed()
        guard url.isFileURL, url.host?.isEmpty != false, url.query == nil, url.fragment == nil,
              url.pathExtension.lowercased() == "png" else { throw ImageGuideRefusal.selection }
        guard !cloudPath(url.path) else { throw ImageGuideRefusal.cloud }

        // Metadata first, so a link, special file or cloud item is never opened.
        let original = try named(url)
        if let refusal = original.refusal { throw refusal }
        if let refusal = try place(url) { throw refusal }
        try proceed()

        var code: Int32 = 0
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            let result = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY)
            if result < 0 { code = errno }
            return result
        }
        guard fd >= 0 else { throw failure(code) }
        defer { close(fd) }
        guard try opened(fd) == original else { throw ImageGuideRefusal.changed }
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw ImageGuideRefusal.nonlocal }

        let length = Int(original.size)
        var data = Data(count: length)
        try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let base = buffer.baseAddress else { throw ImageGuideRefusal.unreadable }
            var offset = 0
            while offset < length {
                try proceed()
                let count = pread(fd, base.advanced(by: offset), min(64 * 1024, length - offset), off_t(offset))
                if count < 0 { throw failure(errno) }
                if count == 0 { throw ImageGuideRefusal.changed }
                offset += count
            }
        }
        try proceed()
        var extra: UInt8 = 0
        guard pread(fd, &extra, 1, off_t(length)) == 0,
              try opened(fd) == original, try named(url) == original else { throw ImageGuideRefusal.changed }
        return data
    }
}
