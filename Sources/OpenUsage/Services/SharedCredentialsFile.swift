import Foundation

/// Local-fork fallback: reads provider keys straight from `~/.claude/.credentials.shared`.
///
/// The owner's `~/.zshrc` only sources that file for TTY shells, so the no-TTY login-shell capture
/// (`LoginShellEnvironment`) never sees those keys. Reading the file directly keeps that shell policy
/// intact while the packaged app still resolves them. Format: `KEY=value` lines, optional `export `,
/// optional matching single/double quotes; no variable expansion. Re-read when the file changes.
final class SharedCredentialsFile: @unchecked Sendable {
    static let shared = SharedCredentialsFile(path: NSString(string: "~/.claude/.credentials.shared").expandingTildeInPath)

    private let path: String
    private let lock = NSLock()
    private var cachedModified: Date?
    private var cachedValues: [String: String] = [:]

    init(path: String) {
        self.path = path
    }

    func value(for name: String) -> String? {
        values()[name]?.nilIfEmpty
    }

    private func values() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date else {
            cachedModified = nil
            cachedValues = [:]
            return [:]
        }
        if modified == cachedModified { return cachedValues }
        do {
            cachedValues = Self.parse(try String(contentsOfFile: path, encoding: .utf8))
        } catch {
            AppLog.warn(.config, "shared credentials file unreadable: \(error.localizedDescription)")
            cachedValues = [:]
        }
        cachedModified = modified
        return cachedValues
    }

    static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<separator])
            guard !key.isEmpty, key.allSatisfy({ $0 == "_" || $0.isLetter || $0.isNumber }) else { continue }
            var value = String(line[line.index(after: separator)...])
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }
}
