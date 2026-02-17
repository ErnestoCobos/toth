import Foundation

// MARK: - AuditLogger Actor

/// Structured audit logger with JSON-lines output and file rotation.
/// Fire-and-forget: callers use `Task { await AuditLogger.shared.log(...) }`.
actor AuditLogger {
    static let shared = AuditLogger()

    private let directory: URL
    private let maxFileSize: Int
    private let maxFiles: Int
    private var fileHandle: FileHandle?
    private var currentFileSize: Int = 0
    private let iso = ISO8601DateFormatter()

    init(
        directory: URL? = nil,
        maxFileSize: Int = 5_000_000, // 5 MB
        maxFiles: Int = 5
    ) {
        self.directory = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".toth-logs")
        self.maxFileSize = maxFileSize
        self.maxFiles = maxFiles
    }

    struct Entry: Codable, Identifiable, Sendable {
        let id: UUID
        let ts: String
        let level: String
        let category: String
        let message: String
        let data: [String: String]?

        init(ts: String, level: String, category: String, message: String, data: [String: String]? = nil) {
            self.id = UUID()
            self.ts = ts
            self.level = level
            self.category = category
            self.message = message
            self.data = data
        }

        // Exclude `id` from JSON persistence — it's ephemeral
        enum CodingKeys: String, CodingKey {
            case ts, level, category, message, data
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = UUID()
            self.ts = try c.decode(String.self, forKey: .ts)
            self.level = try c.decode(String.self, forKey: .level)
            self.category = try c.decode(String.self, forKey: .category)
            self.message = try c.decode(String.self, forKey: .message)
            self.data = try c.decodeIfPresent([String: String].self, forKey: .data)
        }
    }

    func log(
        level: Level = .info,
        category: String = "general",
        message: String,
        data: [String: String]? = nil
    ) {
        let entry = Entry(
            ts: iso.string(from: Date()),
            level: level.rawValue,
            category: category,
            message: message,
            data: data
        )

        // Always print to console (backward compatible behavior)
        let prefix = "[\(level.rawValue.uppercased())]"
        if let data, !data.isEmpty {
            let dataStr = data.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            print("\(prefix) [\(category)] \(message) {\(dataStr)}")
        } else {
            print("\(prefix) [\(category)] \(message)")
        }

        // Write to file
        writeToFile(entry)
    }

    enum Level: String, Sendable, CaseIterable {
        case info
        case warn
        case error
        case audit
    }

    // MARK: - Read Entries

    /// Reads the last `limit` entries from the current log file (newest first).
    func fetchEntries(limit: Int = 200) -> [Entry] {
        let path = currentLogFile()
        guard let data = try? Data(contentsOf: path) else { return [] }
        // Use lenient decoding — replaces invalid UTF-8 bytes instead of returning nil
        let content = String(decoding: data, as: UTF8.self)
        let lines = content.components(separatedBy: "\n").filter { !$0.isEmpty }
        let decoder = JSONDecoder()
        let slice = lines.suffix(limit)
        var entries: [Entry] = []
        entries.reserveCapacity(slice.count)
        for line in slice {
            guard let lineData = line.data(using: .utf8),
                  let entry = try? decoder.decode(Entry.self, from: lineData) else { continue }
            entries.append(entry)
        }
        return entries.reversed() // newest first
    }

    // MARK: - File I/O

    private func writeToFile(_ entry: Entry) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = []
            var line = try encoder.encode(entry)
            line.append(0x0A) // newline

            ensureDirectoryExists()
            let handle = try getOrCreateFileHandle()
            handle.write(line)
            currentFileSize += line.count

            if currentFileSize >= maxFileSize {
                rotateFiles()
            }
        } catch {
            // Silent failure — audit logging must never crash the app
        }
    }

    private func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func currentLogFile() -> URL {
        directory.appendingPathComponent("audit.jsonl")
    }

    private func getOrCreateFileHandle() throws -> FileHandle {
        if let handle = fileHandle {
            return handle
        }
        let path = currentLogFile()
        if !FileManager.default.fileExists(atPath: path.path) {
            FileManager.default.createFile(atPath: path.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: path)
        handle.seekToEndOfFile()
        currentFileSize = Int(handle.offsetInFile)
        fileHandle = handle
        return handle
    }

    private func rotateFiles() {
        fileHandle?.closeFile()
        fileHandle = nil
        currentFileSize = 0

        let fm = FileManager.default
        // Delete oldest if at max
        let oldest = directory.appendingPathComponent("audit.\(maxFiles - 1).jsonl")
        try? fm.removeItem(at: oldest)

        // Shift existing rotated files
        for i in stride(from: maxFiles - 2, through: 1, by: -1) {
            let src = directory.appendingPathComponent("audit.\(i).jsonl")
            let dst = directory.appendingPathComponent("audit.\(i + 1).jsonl")
            try? fm.moveItem(at: src, to: dst)
        }

        // Rotate current to .1
        let current = currentLogFile()
        let first = directory.appendingPathComponent("audit.1.jsonl")
        try? fm.moveItem(at: current, to: first)
    }
}

// MARK: - Backward-Compatible AppLogger

/// Thin wrapper that delegates to AuditLogger. All existing call sites continue to compile.
enum AppLogger {
    nonisolated static func info(_ message: String) {
        Task { await AuditLogger.shared.log(level: .info, message: message) }
    }

    nonisolated static func warn(_ message: String) {
        Task { await AuditLogger.shared.log(level: .warn, message: message) }
    }

    nonisolated static func error(_ message: String) {
        Task { await AuditLogger.shared.log(level: .error, message: message) }
    }

    /// Structured audit log for trading decisions and events.
    nonisolated static func audit(category: String, message: String, data: [String: String]? = nil) {
        Task { await AuditLogger.shared.log(level: .audit, category: category, message: message, data: data) }
    }
}
