import Foundation

/// Lightweight, opt-in diagnostic logger.
///
/// Enable with either:
///   - environment variable `SOUNDBAR_DIAG=1`, or
///   - `defaults write com.soundbar.app soundbar.diagnosticLogging -bool true`
///
/// Writes to `~/Library/Logs/Soundbar.log`, truncating at the start of each
/// run so the file always reflects the current session. Off by default; the
/// write path is only touched on the main thread (never the realtime IOProc).
public enum DiagLog {
    public static let enabled: Bool = {
        if ProcessInfo.processInfo.environment["SOUNDBAR_DIAG"] == "1" { return true }
        return UserDefaults.standard.bool(forKey: "soundbar.diagnosticLogging")
    }()

    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("Soundbar.log")
    }()

    // Called only from the main thread (engine control paths); not Sendable-safe
    // but never touched concurrently.
    nonisolated(unsafe) private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let queue = DispatchQueue(label: "com.soundbar.diag")

    /// Truncates the log and writes a header. Call once at engine start.
    public static func begin(_ header: String) {
        guard enabled else { return }
        let line = "\(formatter.string(from: Date())) ===== \(header) =====\n"
        try? line.data(using: .utf8)?.write(to: url)
    }

    public static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let line = "\(formatter.string(from: Date())) \(message())\n"
        let data = Data(line.utf8)
        queue.async {
            if let fh = try? FileHandle(forWritingTo: url) {
                defer { try? fh.close() }
                fh.seekToEndOfFile()
                fh.write(data)
            } else {
                try? data.write(to: url)
            }
        }
    }
}
