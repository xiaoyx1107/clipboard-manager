import Foundation
import CryptoKit

/// Stores large or binary payloads as files, content-addressed by SHA-256.
/// Metadata stays in CoreData; this keeps the SQLite store small.
public struct PayloadStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Writes data if absent and returns the file URL. Identical content shares one file.
    public func store(data: Data, fileExtension: String) throws -> (url: URL, sha256: String) {
        let hash = PayloadStore.sha256Hex(of: data)
        let url = directory.appendingPathComponent("\(hash).\(fileExtension)")
        if !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
        }
        return (url, hash)
    }

    public func remove(path: String) {
        let url = URL(fileURLWithPath: path)
        guard url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
