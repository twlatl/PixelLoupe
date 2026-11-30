import CoreML
import CryptoKit
import Foundation

/// A Core ML model that isn't in the app: downloaded the first time it's wanted, compiled, and kept in Application
/// Support (Remove's inpainting model, RAW-260; AI Denoise's, RAW-316).
///
/// Where it's downloaded from is a key in the app's Info.plist (a zipped, compiled `.mlmodelc`, `.mlpackage` or
/// `.mlmodel`), checked against a SHA-256 under another key; without a URL the model is `unavailable`, unless one is
/// already installed (copied there, or a test's).
nonisolated final class DownloadedModel: @unchecked Sendable {
    enum State: Equatable, Sendable {
        /// No download location is configured.
        case unavailable
        case notDownloaded
        case downloading(progress: Double)
        case ready
        case failed(String)
    }

    let downloadURL: URL?
    /// The download's SHA-256 (hex); a download that doesn't match isn't installed.
    let checksum: String?
    let directory: URL
    /// The compiled model's name in `directory`, without `.mlmodelc`.
    let name: String
    /// Posted on the main thread when the state changes (downloading progress, ready, failed).
    let didChange: Notification.Name
    private let lock = NSLock()
    private var _state: State
    private var task: URLSessionDownloadTask?
    private var observation: NSKeyValueObservation?
    /// Called (under no lock) after a new model is installed, so its owner drops the one it loaded.
    var onInstall: (@Sendable () -> Void)?

    init(name: String, downloadURL: URL?, checksum: String?, directory: URL, didChange: Notification.Name) {
        self.name = name
        self.downloadURL = downloadURL
        self.checksum = checksum?.lowercased()
        self.directory = directory
        self.didChange = didChange
        _state = .unavailable
        let installed = FileManager.default.fileExists(atPath: compiledURL.path)
        _state = installed ? .ready : (downloadURL == nil ? .unavailable : .notDownloaded)
    }

    /// The Info.plist's URL under `key`.
    static func infoURL(_ key: String) -> URL? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap(URL.init(string:))
    }

    /// Application Support's Models folder, or the folder the environment variable `override` names (tests).
    static func directory(override: String) -> URL {
        if let path = ProcessInfo.processInfo.environment[override] { return URL(filePath: path) }
        return URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "PixelLoupe").appending(path: "Models")
    }

    var compiledURL: URL { directory.appending(path: "\(name).mlmodelc") }

    var state: State { lock.withLock { _state } }

    private func setState(_ state: State) {
        lock.withLock { _state = state }
        let name = didChange
        Task { @MainActor in NotificationCenter.default.post(name: name, object: self) }
    }

    var isAvailable: Bool { state == .ready }

    /// Changes when a new model is installed, for cache keys.
    var identifier: String {
        let date = (try? FileManager.default.attributesOfItem(atPath: compiledURL.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(name.lowercased())-\(Int(date))"
    }

    /// The installed model, loaded with `configuration`; nil when it isn't installed or won't load.
    func load(_ configuration: MLModelConfiguration) -> MLModel? {
        guard FileManager.default.fileExists(atPath: compiledURL.path) else { return nil }
        return try? MLModel(contentsOf: compiledURL, configuration: configuration)
    }

    // MARK: - Downloading

    /// Starts downloading the model, unless it's there, downloading, or has nowhere to come from.
    func download() {
        guard let downloadURL else { return }
        switch state {
        case .ready, .downloading, .unavailable: return
        case .notDownloaded, .failed: break
        }
        setState(.downloading(progress: 0))
        let task = URLSession.shared.downloadTask(with: downloadURL) { [self] location, response, error in
            guard let location, error == nil else {
                setState(.failed(error?.localizedDescription ?? "The download failed."))
                return
            }
            // A server's error page arrives as a download too: say what went wrong rather than checking its sum.
            if let message = Self.failureMessage(for: response) {
                setState(.failed(message))
                return
            }
            do {
                if let checksum, try Self.sha256(of: location) != checksum {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "The downloaded model isn't the one expected."])
                }
                try install(from: location, name: downloadURL.lastPathComponent)
                setState(.ready)
            } catch {
                setState(.failed(error.localizedDescription))
            }
        }
        observation = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            self?.setState(.downloading(progress: progress.fractionCompleted))
        }
        lock.withLock { self.task = task }
        task.resume()
    }

    /// Why a finished download isn't the model, from the server's answer, or nil when it answered with the file.
    static func failureMessage(for response: URLResponse?) -> String? {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return nil }
        if http.statusCode == 404 { return "The model isn't on the server (HTTP 404)." }
        return "The server answered \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode)) (HTTP \(http.statusCode))."
    }

    /// The file's SHA-256, in hex, read a megabyte at a time.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Moves a downloaded model into place, unzipping and compiling it as needed.
    private func install(from location: URL, name: String) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let work = fileManager.temporaryDirectory.appending(path: UUID().uuidString)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        var model = work.appending(path: name)
        try fileManager.moveItem(at: location, to: model)
        if model.pathExtension == "zip" {
            let unzip = Process()
            unzip.executableURL = URL(filePath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", model.path, work.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard let found = try fileManager.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                .first(where: { ["mlmodelc", "mlmodel", "mlpackage"].contains($0.pathExtension) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            model = found
        }
        let compiled = model.pathExtension == "mlmodelc" ? model : try MLModel.compileModel(at: model)
        if fileManager.fileExists(atPath: compiledURL.path) { try fileManager.removeItem(at: compiledURL) }
        try fileManager.moveItem(at: compiled, to: compiledURL)
        onInstall?()
    }
}
