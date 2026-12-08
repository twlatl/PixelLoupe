import Foundation
import Synchronization

/// Access to memory cards and other drives the user gave the app (RAW-334). In the App Sandbox a volume can't be read
/// until the user chooses it in an open panel, the first time it's used for an import; its bookmark is kept by the
/// volume's UUID, so the same card is read straight away next time. Outside the sandbox every volume can be read and
/// nothing is asked or kept.
nonisolated final class VolumeAccess: Sendable {
    static let shared = VolumeAccess(defaults: Defaults.store)
    static let defaultsKey = "VolumeBookmarks"

    // UserDefaults is thread-safe.
    nonisolated(unsafe) private let defaults: UserDefaults
    /// Access started through a saved bookmark, by volume UUID, kept until the app quits.
    private let held = Mutex<[String: ScopedAccess]>([:])

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The volume `url` is on, unless it's the startup disk.
    static func volume(containing url: URL) -> URL? {
        guard let volume = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume,
              volume.path(percentEncoded: false) != "/" else { return nil }
        return volume
    }

    /// The volume's UUID, which stays the same between mounts; its name for a volume without one.
    static func identifier(of volume: URL) -> String? {
        let values = try? volume.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        return values?.volumeUUIDString ?? values?.volumeName.map { "name:" + $0 }
    }

    /// Starts access to `volume` through the bookmark saved when the user first chose it. Returns whether there was one
    /// and access started (or had already).
    @discardableResult
    func startAccessing(_ volume: URL) -> Bool {
        guard let id = Self.identifier(of: volume) else { return false }
        if held.withLock({ $0[id]?.isActive == true }) { return true }
        guard let bookmark = bookmarks[id], let resolved = SecurityScopedBookmark.resolve(bookmark) else { return false }
        let access = ScopedAccess(url: resolved.url)
        guard access.isActive else { return false }
        held.withLock { $0[id] = access }
        if resolved.isStale, let refreshed = SecurityScopedBookmark.make(for: resolved.url) { save(refreshed, for: id) }
        return true
    }

    /// Keeps a bookmark to a volume the user just chose, so it's read without asking next time.
    func remember(_ volume: URL) {
        guard let id = Self.identifier(of: volume), let bookmark = SecurityScopedBookmark.make(for: volume) else { return }
        save(bookmark, for: id)
    }

    private var bookmarks: [String: Data] {
        defaults.dictionary(forKey: Self.defaultsKey) as? [String: Data] ?? [:]
    }

    private func save(_ bookmark: Data, for id: String) {
        var bookmarks = bookmarks
        bookmarks[id] = bookmark
        defaults.set(bookmarks, forKey: Self.defaultsKey)
    }
}
