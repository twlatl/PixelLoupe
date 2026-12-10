import AppKit
import OSLog
import Synchronization

/// Security-scoped bookmarks: how PixelLoupe remembers the files and folders the user gave it, so it can reach them again
/// after a relaunch when it runs in the App Sandbox (the App Store build, and an iPad app) (RAW-334). A plain path is
/// enough without the sandbox, and every bookmark is stored beside the path it stands for, so the open-source build works
/// as it always has and a bookmark that can't be made or resolved falls back to the path.
///
/// Creating a bookmark only works for a location the app can reach right now: always without the sandbox, and in it
/// only for one the user chose in an open panel (or dropped) this session, or one under such a location.
nonisolated enum SecurityScopedBookmark {
    static let logger = Logger(subsystem: "net.pixegen.PixelLoupe", category: "Bookmarks")

    /// A bookmark to `url`, or nil when the app can't reach it (it's missing, or the sandbox hasn't been given it).
    static func make(for url: URL, readOnly: Bool = false) -> Data? {
        var options: URL.BookmarkCreationOptions = [.withSecurityScope]
        if readOnly { options.insert(.securityScopeAllowOnlyReadAccess) }
        do {
            return try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            logger.debug("No bookmark for \(url.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    struct Resolved {
        /// Where the bookmarked item is now. Access to it starts with ``ScopedAccess``; a URL made again from its path
        /// doesn't carry the bookmark's scope.
        var url: URL
        /// The item moved or was renamed (or the bookmark is old): make a new bookmark while access lasts.
        var isStale: Bool
    }

    /// Where `data` points now. Doesn't mount a volume that isn't mounted, or show any UI.
    static func resolve(_ data: Data) -> Resolved? {
        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &isStale)
            return Resolved(url: url, isStale: isStale)
        } catch {
            logger.debug("Bookmark didn't resolve: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Starts access to a bookmarked location. Resolves `bookmark` when there is one and starts access through it,
    /// otherwise uses `path` as it is. `refreshed` is a new bookmark to store in place of a stale one (or the first one,
    /// for a location remembered only by its path), made once access has started.
    static func access(bookmark: Data?, path: String, isDirectory: Bool, readOnly: Bool = false)
        -> (access: ScopedAccess, refreshed: Data?) {
        if let bookmark, let resolved = resolve(bookmark) {
            let access = ScopedAccess(url: resolved.url)
            return (access, resolved.isStale ? make(for: resolved.url, readOnly: readOnly) : nil)
        }
        let url = URL(filePath: path, directoryHint: isDirectory ? .isDirectory : .notDirectory)
        return (ScopedAccess(url: url), make(for: url, readOnly: readOnly))
    }

    /// Places chosen in Settings and presets (export folders, editor apps), each accessed once and kept open until the
    /// app quits, by path.
    private static let held = Mutex<[String: ScopedAccess]>([:])

    /// The URL to use for a place chosen in Settings or a preset and stored as a path and a bookmark: resolved through
    /// the bookmark, with access started and kept until the app quits, or `path` as it is when there's no bookmark or
    /// it doesn't resolve.
    static func url(bookmark: Data?, path: String, isDirectory: Bool) -> URL {
        let fallback = URL(filePath: path, directoryHint: isDirectory ? .isDirectory : .notDirectory)
        guard let bookmark else { return fallback }
        if let access = held.withLock({ $0[path] }) { return access.url }
        guard let resolved = resolve(bookmark) else { return fallback }
        let access = ScopedAccess(url: resolved.url)
        return held.withLock { held in
            if let existing = held[path] { return existing.url }
            held[path] = access
            return access.url
        }
    }

    /// Whether `url` is `ancestor` or inside it.
    static func url(_ url: URL, isWithin ancestor: URL) -> Bool {
        let path = url.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
        let root = ancestor.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
        return root == "/" || path == root || path.hasPrefix(root + "/")
    }
}

/// Access to a security-scoped location, held until ``stop()`` or until it's released. Access to a URL that didn't come
/// from a bookmark or an open panel is simply not started, so holding one costs nothing outside the sandbox.
nonisolated final class ScopedAccess: Sendable {
    let url: URL
    private let isAccessing: Mutex<Bool>

    init(url: URL) {
        self.url = url
        isAccessing = Mutex(url.startAccessingSecurityScopedResource())
    }

    /// Whether access was started (and not yet stopped).
    var isActive: Bool { isAccessing.withLock { $0 } }

    func stop() {
        let wasAccessing = isAccessing.withLock { value in
            defer { value = false }
            return value
        }
        if wasAccessing { url.stopAccessingSecurityScopedResource() }
    }

    deinit { stop() }
}

/// Asks the user to give PixelLoupe a folder (or volume) it can't reach yet, in an open panel that starts there.
enum AccessRequest {
    /// Shows the open panel for `url` (as a sheet on `window` when there is one) and returns the folder the user
    /// chose, or nil if they cancelled or chose a folder that doesn't hold `url`.
    static func folder(
        _ url: URL, message: String, prompt: String = String(localized: "Grant Access"), in window: NSWindow?
    ) async -> URL? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.prompt = prompt
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = url
        let response: NSApplication.ModalResponse
        if let window, window.attachedSheet == nil {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        guard response == .OK, let chosen = panel.url else { return nil }
        guard SecurityScopedBookmark.url(url, isWithin: chosen) else {
            SecurityScopedBookmark.logger.info("Chose \(chosen.path(percentEncoded: false), privacy: .public), which doesn't hold \(url.path(percentEncoded: false), privacy: .public)")
            return nil
        }
        return chosen
    }

    /// Whether the app can list `folder` now: false in the sandbox until the user has given it the folder.
    nonisolated static func canRead(_ folder: URL) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) != nil
    }
}
