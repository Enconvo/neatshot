import Foundation

/// Free space, checked before a capture or an export is written, as recordings already check it: a disk that is too
/// full says so ("Not enough disk space") before anything is half-written.
enum DiskSpace {
    /// Left free beyond the file itself: a write takes more room than its bytes for a moment, and macOS needs some.
    static let margin: Int64 = 25_000_000
    /// The room on the disk that holds `url` for a file of `needed` bytes, or nil when it can't be read. The free space
    /// alone reads at once; what macOS could also free (purgeable caches) takes a few milliseconds, so it's only read
    /// when the free space falls short. Tests set it to fill the disk.
    static var available: (_ url: URL, _ needed: Int64) -> Int64? = { url, needed in
        if let free = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity, Int64(free) >= needed {
            return Int64(free)
        }
        return ScreenRecorder.availableCapacity(url)
    }

    /// Throws the error a full disk would when `bytes` and the margin don't fit where `url` is.
    static func ensureRoom(for bytes: Int64, at url: URL) throws {
        let needed = max(0, bytes) + margin
        guard let free = available(url, needed), free < needed else { return }
        throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSURLErrorKey: url])
    }
}
