import Foundation
import OSLog

/// Small, privacy-preserving diagnostics channel shared by the app and keyboard extension.
/// It deliberately records lifecycle facts only; no transcript, audio, prompt, or input text.
nonisolated enum VoiceDiagnostics {
  private static let logger = Logger(subsystem: "app.openless.ios", category: "voice-diagnostics")
  private static let queue = DispatchQueue(label: "app.openless.voice-diagnostics", qos: .utility)
  private static let maxBytes = 256 * 1024
  private static let retainedBytes = 192 * 1024

  static func record(_ event: String, fields: [String: String] = [:]) {
    let bundle = Bundle.main.bundleIdentifier ?? "unknown"
    let process = String(ProcessInfo.processInfo.processIdentifier)
    let normalized = fields
      .sorted { $0.key < $1.key }
      .map { "\($0.key)=\(sanitize($0.value))" }
      .joined(separator: " ")
    let line = "\(ISO8601DateFormatter().string(from: Date())) bundle=\(bundle) pid=\(process) event=\(sanitize(event))\(normalized.isEmpty ? "" : " \(normalized)")\n"

    logger.info("\(line, privacy: .public)")
    queue.async {
      append(line)
    }
  }

  static func read() -> String {
    queue.sync {
      guard let url = fileURL(), let data = try? Data(contentsOf: url) else { return "" }
      return String(data: data, encoding: .utf8) ?? ""
    }
  }

  static func clear() {
    queue.sync {
      guard let url = fileURL() else { return }
      try? FileManager.default.removeItem(at: url)
    }
    record("log_cleared")
  }

  private static func append(_ line: String) {
    guard let url = fileURL(), let data = line.data(using: .utf8) else { return }
    do {
      if !FileManager.default.fileExists(atPath: url.path) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
      }
      let handle = try FileHandle(forWritingTo: url)
      try handle.seekToEnd()
      try handle.write(contentsOf: data)
      try handle.close()

      if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
         let size = values.fileSize,
         size > maxBytes,
         let current = try? Data(contentsOf: url)
      {
        let kept = current.suffix(retainedBytes)
        try Data(kept).write(to: url, options: .atomic)
      }

    } catch {
      logger.error("diagnostic file write failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func fileURL() -> URL? {
    SharedContainer.containerURL?.appendingPathComponent("voice-pip-diagnostics.log", isDirectory: false)
  }

  private static func sanitize(_ value: String) -> String {
    value.replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "|", with: "/")
  }
}
